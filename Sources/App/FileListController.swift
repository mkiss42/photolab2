// FileListController.swift
// The file list: an outline (folders expand in place with disclosure triangles, like Finder's list view).
// Loads folders off the main thread, sorts, shows columns, watches for changes.
// Also shows search results (a flat list with an extra "Folder" column).

import AppKit

/// One row in the outline.
final class FileNode {
    var entry: FileEntry
    weak var parent: FileNode?
    /// nil = not loaded yet.
    var children: [FileNode]? = nil
    /// PhotoLab sets: this row stands for these files (RAW + JPEG + XMP...); empty for ordinary rows.
    var members: [FileEntry] = []
    var loading = false
    var error: ReadProblem? = nil
    /// alpha.122: its children were carried over from before a reload (shown at once, read again quietly).
    var needsRefresh = false
    /// alpha.167 (user): an expanded virtual folder (Elvis) with more children than loaded - its own pager, used
    /// when its last row comes into view (FileListController.checkNodePaging).
    var pager: AnyObject? = nil
    var pagerBusy = false

    init(_ entry: FileEntry, parent: FileNode?) {
        self.entry = entry
        self.parent = parent
    }

    var path: String { return entry.path }
    /// Every file this row stands for.
    var entries: [FileEntry] { return members.isEmpty ? [entry] : members }
}

final class FileListController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    struct ColumnDef {
        let id: String
        let title: String
        let width: CGFloat
        let minWidth: CGFloat
        let sortKey: SortColumn?
    }

    /// Name first and widest; the others are compact by default and sit on the right edge.
    static let columns: [ColumnDef] = [
        ColumnDef(id: "name", title: "Name", width: 400, minWidth: 140, sortKey: .name),
        ColumnDef(id: "folder", title: "Folder", width: 180, minWidth: 60, sortKey: nil),
        ColumnDef(id: "match", title: "Match", width: 64, minWidth: 44, sortKey: .match),
        ColumnDef(id: "modified", title: "Modified", width: 84, minWidth: 64, sortKey: .modified),
        ColumnDef(id: "created", title: "Created", width: 84, minWidth: 64, sortKey: .created),
        ColumnDef(id: "added", title: "Added", width: 84, minWidth: 64, sortKey: .added),
        ColumnDef(id: "size", title: "Size", width: 64, minWidth: 44, sortKey: .size),
        ColumnDef(id: "kind", title: "Kind", width: 70, minWidth: 44, sortKey: .kind),
        // PhotoLab: "NEF+JPG+XMP" for a set, the extension for other files.
        ColumnDef(id: "ext", title: "Ext", width: 80, minWidth: 40, sortKey: nil),
    ]

    let table = FileTableView()
    let scroll = NSScrollView()
    private(set) var path = ""
    private(set) var roots: [FileNode] = [] {
        didSet { rootFilterCache = nil; filterCache.removeAll(); scheduleRootsChanged() }
    }
    /// Told (once per run-loop turn) whenever the top-level items change: the thumbnail grid follows it.
    var onRootsChanged: (() -> Void)?
    private var rootsChangePending = false

    private func scheduleRootsChanged() {
        if rootsChangePending { return }
        rootsChangePending = true
        DispatchQueue.main.async { [weak self] in
            self?.rootsChangePending = false
            self?.onRootsChanged?()
        }
    }

    /// Narrowest useful width: the name column showing about 10 characters (after the icon) plus every
    /// other visible column at its narrowest, the scroll bar and the column gaps.
    var minimumUsefulWidth: CGFloat {
        let charW = ThemeManager.shared.font.pointSize * 0.6
        var w: CGFloat = 26 + 10 * charW + 16
        for c in table.tableColumns where !c.isHidden && c.identifier.rawValue != "name" {
            w += c.minWidth + table.intercellSpacing.width
        }
        return ceil(w)
    }

    /// Top-level items in their current order (the folder's contents, or search results).
    /// Every file at the top level (a set row's members each), as the thumbnail grid and tools want them.
    var rootEntries: [FileEntry] { return roots.flatMap { $0.entries } }

    /// PhotoLab: the pane's known stars / colour classes (photography mode), for the preview's caption.
    var factsProvider: ((String) -> PhotoFacts?)?

    /// PhotoLab: show sets (RAW + JPEG + sidecar) as one row - the pane turns it on in the list view.
    var groupSets = false

    /// Rows, sets and files at the top level ("7 items (1 set, 9 total)").
    var setCounts: (rows: Int, sets: Int, files: Int) {
        return FileSets.counts(roots.map { ($0.entry, $0.members) })
    }

    /// Sets on/off changed: rebuild the rows from what is loaded (no new listing), keeping folders as
    /// they are (opened, with their contents).
    func regroup() {
        let keep = selectedPaths()
        let sort = currentSort
        func level(_ nodes: [FileNode], parent: FileNode?) -> [FileNode] {
            var folders: [String: FileNode] = [:]
            for n in nodes where n.members.isEmpty && n.entry.kind != .file { folders[n.path] = n }
            let made = sortedNodes(nodes.flatMap { $0.entries }, parent: parent, sort: sort)
            return made.map { m in
                if let f = folders[m.path] {
                    if let c = f.children { f.children = level(c, parent: f) }
                    return f
                }
                return m
            }
        }
        retire(roots)
        roots = level(roots, parent: nil)
        table.reloadData()
        select(paths: keep, scroll: false)
    }
    private(set) var result = FolderReadResult()
    private(set) var loading = false
    private(set) var loadMillis = 0
    /// alpha.73 (user): every new window or pane starts sorted by Name, whatever the others use.
    var spec: SortSpec = SortSpec(column: .name, ascending: true, foldersFirst: Prefs.foldersFirst)

    /// Search results mode: flat list, nothing expands, "Folder" column shown.
    private(set) var resultsMode = false
    /// "Similar to" searches show how close each match is.
    var showMatchColumn = false
    /// P25: results ranked by a score (matchDistance = (1 - score) x 10000): shown as the score, kept in
    /// that order, replaced as the ranking improves.
    var scoreResults = false

    /// 1.0.0-alpha.22 Archives: folders that are not on disk (Find Anything indexes). A path the source
    /// handles is listed by it (off the main thread) and shown like search results, without the Folder
    /// column; nothing reads the disk, watches or expands it.
    static var virtualSource: VirtualFolderSource?
    private(set) var virtualFolder = false
    /// Status line of the virtual folder shown.
    private(set) var virtualStatus = ""
    /// alpha.136: a virtual source that loads in pages (Elvis) keeps its "what comes next" here; cleared by
    /// every new listing or search. The source hands it over in `virtualHandOver` just before its completion.
    var virtualPaging: AnyObject?
    static var virtualHandOver: AnyObject?
    /// alpha.167 (user): loads a folder pager's next page (Elvis: 200) - entries, or nil (and a reason) when it failed;
    /// `more`: there is still more after it.
    static var virtualPageLoader: ((AnyObject, @escaping (_ entries: [FileEntry]?, _ more: Bool) -> Void) -> Void)?
    /// How far below the view a last row may be and still start its next page (screens).
    static let pagePrefetch: CGFloat = 1.0
    /// alpha.136: the list's sort (column rawValue, ascending) while a virtual source is asked for a listing,
    /// so a paged source can ask its server for the same order.
    /// alpha.138: the server order (Elvis's sort= value) asked for by the listing being made; set from
    /// `serverSortProvider` (the pane) or this list's column, read by the paged source when it is called.
    static var virtualRequestSort = "filename"
    var serverSortProvider: (() -> String)?
    /// alpha.154: called just before a virtual source is asked (Elvis: the pane's filters for the question).
    var beforeVirtualRequest: (() -> Void)?
    /// The server order the shown virtual listing was asked in.
    private(set) var virtualServerSort = ""
    /// alpha.138: a paged virtual place (Elvis) is shown in the server's order - never sorted here.
    var keepsServerOrder: Bool { return ElvisCatalog.isElvis(path) && (virtualFolder || virtualPaging != nil || resultsMode) }
    /// alpha.138: the column header was clicked where the server orders (Elvis search results): ask again.
    var onServerSortChanged: (() -> Void)?

    /// alpha.136: this list's sort, for a server that returns pages in order (Elvis).
    var sortForServer: String { return ElvisCatalog.sortParam(currentSort.column.rawValue, ascending: currentSort.ascending) }

    /// alpha.136: a paged virtual source's status line, as more pages arrive.
    func setVirtualStatus(_ s: String) { virtualStatus = s }

    var onLoaded: (() -> Void)?
    /// 0.17: a remembered network listing is being checked in the background (spinner bottom right).
    var onBackgroundCheck: ((Bool) -> Void)?
    /// 0.17: true while a name is being edited in place - background reloads wait until it is done.
    var holdReloads: (() -> Bool)?
    var onSelectionChanged: (() -> Void)?
    /// 0.18.15: rows shown changed (a folder opened or closed in the list): the item count follows.
    var onRowsChanged: (() -> Void)?
    var onOpen: ((FileEntry) -> Void)?
    var onFolderGone: ((String) -> Void)?
    /// alpha.96: the folder shown was renamed (old path, new path).
    var onFolderRenamed: ((String, String) -> Void)?

    private var token = 0 {
        didSet { currentToken.value = token }
    }
    private let currentToken = AtomicInt()
    private var expandedPaths = Set<String>()
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    let quickLook = QuickLookSource()
    private var tagObserver: NSObjectProtocol?

    /// Colour tags arrived for some paths: redraw just those visible rows' names.
    private var tagCheckTimer: Timer?
    private var pendingObserver: NSObjectProtocol?

    /// Shares only (local changes come from FSEvents), only while the window is on screen.
    private func checkVisibleTags() {
        guard let w = table.window, w.isVisible, w.occlusionState.contains(.visible), !loading,
            IOLog.isNetworkPath(path) else { return }
        let visible = table.rows(in: table.visibleRect)
        if visible.length <= 0 { return }
        var paths: [String] = []
        for r in visible.location..<(visible.location + visible.length) {
            if let n = table.item(atRow: r) as? FileNode { paths.append(n.path) }
        }
        TagCache.shared.recheck(paths)
    }

    private func tagsRead(_ paths: Set<String>) {
        let visible = table.rows(in: table.visibleRect)
        if visible.length <= 0 { return }
        var rows = IndexSet()
        for r in visible.location..<(visible.location + visible.length) {
            if let n = table.item(atRow: r) as? FileNode, paths.contains(n.path) || n.members.contains(where: { paths.contains($0.path) }) { rows.insert(r) }
        }
        if !rows.isEmpty { table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
    }
    /// Files dropped: (paths, destination folder, move). Set by the pane.
    var onDrop: (([String], String, Bool) -> Void)?
    /// alpha.84: a path dragged in from Comm - the pane goes there (path, is a folder).
    var onGoTo: ((String, Bool) -> Void)?
    /// alpha.76: items dragged out were moved by another app (Finder, same volume): the list is read again.
    var onMovedAway: (() -> Void)?
    /// alpha.90: files dragged onto the Dock's Trash (the pane moves them to the Trash, as Finder does).
    var onDraggedToTrash: (([String]) -> Void)?

    /// Set before loading a folder to restore its earlier scroll position.
    var pendingScrollY: CGFloat?
    private var restoredScroll = false

    func scrollTo(y: CGFloat) {
        table.layoutSubtreeIfNeeded()
        // Header-aware: the top is one header-height above 0 (see FileTableView.scrollListTo).
        table.scrollListTo(y: y)
        restoredScroll = true
    }

    var scrollY: CGFloat { return scroll.contentView.bounds.origin.y }
    /// Folders whose watch events proved false; 3 within 10 s pauses watching that folder.
    private var falseAlarms: [String: [Date]] = [:]
    private var watchPaused: Set<String> = []
    private var reloadScheduled = Set<String>()
    private let cornerFill = FillView()

    /// Folder reads for expanded folders: a few at a time, so expanding a big tree can't flood the system.
    private let childQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Optional folder sizes: counted in the background, two folders at a time, after the list is shown.
    private let sizeQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    private let sizeGeneration = AtomicInt()
    private var folderSizeCache: [String: Int64] = [:]
    private var sizeResortScheduled = false

    /// Folders being opened with Option (all subfolders too). Capped so a huge tree can't run away.
    private var recursiveRoots = Set<String>()
    private var recursiveCount = 0
    static let recursiveLimit = 3000
    /// NSOutlineView does not retain its items. Replaced nodes are kept alive until the view has moved on.
    private var retired: [[FileNode]] = []

    /// 0.17.1: the pane is closing. NSOutlineView does NOT keep its rows' items alive, so it must be
    /// emptied while its data source is still there, and the old rows kept alive a little longer - a
    /// pane closed while the view was still being drawn or a folder still loading (Cmd-W quickly, several
    /// times) otherwise pointed at rows that were already gone and Find crashed.
    func shutdown() {
        token += 1                       // every load, child read and size count still running is ignored
        childQueue.cancelAllOperations()
        sizeQueue.cancelAllOperations()
        sizeGeneration.value += 1
        stopWatching()
        if let o = tagObserver { NotificationCenter.default.removeObserver(o); tagObserver = nil }
        tagCheckTimer?.invalidate(); tagCheckTimer = nil
        if let o = pendingObserver { NotificationCenter.default.removeObserver(o); pendingObserver = nil }
        TagWatcher.shared.watch(owner: self, folder: nil)
        onRootsChanged = nil; onLoaded = nil; onSelectionChanged = nil; onRowsChanged = nil; onOpen = nil; onFolderGone = nil
        onDrop = nil; onGoTo = nil; onBackgroundCheck = nil; holdReloads = nil
        let old = roots + retired.flatMap { $0 }
        FileListController.graveyard.append(old)
        roots = []
        expandedPaths.removeAll()
        loading = false
        table.reloadData()
        table.delegate = nil
        table.dataSource = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if !FileListController.graveyard.isEmpty { FileListController.graveyard.removeFirst() }
        }
    }
    private static var graveyard: [[FileNode]] = []

    private func retire(_ nodes: [FileNode]?) {
        guard let n = nodes, !n.isEmpty else { return }
        retired.append(n)
        DispatchQueue.main.async { [weak self] in
            guard let s = self, !s.retired.isEmpty else { return }
            s.retired.removeFirst()
        }
    }


    override init() {
        super.init()
        for def in FileListController.columns {
            let c = NSTableColumn(identifier: itemID(def.id))
            c.headerCell = ThemedHeaderCell(textCell: def.title)
            c.width = def.width
            c.minWidth = def.minWidth
            if let k = def.sortKey { c.sortDescriptorPrototype = NSSortDescriptor(key: k.rawValue, ascending: true) }
            c.resizingMask = def.id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            table.addTableColumn(c)
        }
        table.outlineTableColumn = table.tableColumns.first
        for c in table.tableColumns where c.identifier.rawValue != "name" {
            c.width = FileListController.chosenWidth(c.identifier.rawValue)
        }
        // The Name column absorbs all width changes, so the other columns stay on the right edge.
        // "First column only" is raw value 5; its Swift name differs between SDKs, the number does not.
        if let firstOnly = NSTableView.ColumnAutoresizingStyle(rawValue: 5) {
            table.columnAutoresizingStyle = firstOnly
        }
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = true
        table.allowsColumnResizing = true
        table.allowsTypeSelect = true
        table.focusRingType = .none
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.indentationPerLevel = 16
        table.autoresizesOutlineColumn = false
        table.selectionHighlightStyle = .regular
        table.rowSizeStyle = .custom
        table.dataSource = self
        table.delegate = self
        table.quickLook = quickLook
        tagObserver = NotificationCenter.default.addObserver(forName: .findTagsRead, object: nil, queue: .main) { [weak self] n in
            guard let s = self, let paths = n.userInfo?["paths"] as? [String] else { return }
            s.tagsRead(Set(paths))
        }
        pendingObserver = NotificationCenter.default.addObserver(forName: MetaPending.changed, object: nil, queue: .main) { [weak self] n in
            guard let s = self, let paths = n.userInfo?["paths"] as? [String] else { return }
            s.tagsRead(Set(paths))   // the same row refresh
        }
        // PhotoLab: tags changed by other Macs on a share - a light check of the rows on screen every 5 s.
        tagCheckTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.checkVisibleTags() }
        quickLook.table = table
        quickLook.selection = { [weak self] in return self?.selectedPaths() ?? [] }
        table.onSpace = { [weak self] in self?.previewSelection() }
        table.onOptionSpace = { [weak self] in
            guard let s = self else { return }
            if !FastPreview.shared.isVisible { s.quickLook.close(); FastPreview.shared.toggle(for: s) }
            FastPreview.shared.toggleFill()
        }
        table.onEscape = {
            if FastPreview.shared.isVisible { FastPreview.shared.close(); return true }
            return false
        }
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        // To other apps: copy, move or "generic" (VLC, older apps accept only that). alpha.76 (user): no
        // alias any more - with copy and move offered, Finder copies onto another volume or a share and
        // moves within the same volume (Option / Cmd change it there, as for Finder's own drags).
        table.setDraggingSourceOperationMask(FileDrag.toOtherApps, forLocal: false)
        // Inside Find: copy or move (onto folders, other panes, the sidebar).
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.registerForDraggedTypes(FileDrag.types)
        if spec.column == .name || FileListController.columns.contains(where: { $0.sortKey == spec.column }) {
            table.sortDescriptors = [NSSortDescriptor(key: spec.column.rawValue, ascending: spec.ascending)]
        }
        let headerMenu = NSMenu()
        for def in FileListController.columns where def.id != "name" && def.id != "folder" && def.id != "match" {
            let mi = NSMenuItem(title: def.title == "Modified" ? "Date Modified" : (def.title == "Created" ? "Date Created" : (def.title == "Added" ? "Date Added" : def.title)),
                                action: #selector(toggleColumn(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = def.id
            headerMenu.addItem(mi)
        }
        table.headerView?.menu = headerMenu
        table.cornerView = cornerFill
        scroll.documentView = table
        // alpha.89: open folders are watched while their contents are on screen (TreeViewport).
        viewport = TreeViewport(outline: table, pathOf: { item in
            guard let n = item as? FileNode, n.entry.kind == .directory else { return nil }
            return n.path
        }, watched: { [weak self] in
            guard let s = self else { return [] }
            return Set(s.watchers.keys).union(s.watchOpening).subtracting([s.path])
        }, apply: { [weak self] start, stop in self?.viewportApply(start: start, stop: stop) })
        scroll.hasVerticalScroller = true
        // alpha.165: a pane narrower than its columns scrolls sideways (the side columns keep their widths).
        scroll.hasHorizontalScroller = true
        scroll.verticalScroller = ThemedScroller()
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        // alpha.165: fitted whenever the visible width changes (splits, the Info panel, window size, search).
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized(_:)),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(widthsChangedElsewhere(_:)),
                                               name: FileListController.columnWidthsChanged, object: nil)
        applyVisibleColumns()
        applyTheme()
    }

    deinit {
        viewport?.invalidate()
        stopWatching()
    }

    private var viewport: TreeViewport?
    /// When each open folder was last listed (a folder that could not be watched is not listed again
    /// each time the screen moves).
    private var listedAt: [String: Date] = [:]

    /// The list became visible again (view switch) or was redrawn: work out the watches again.
    func viewportChanged() { viewport?.setNeedsUpdate() }

    private func viewportApply(start: Set<String>, stop: Set<String>) {
        for p in stop where p != path {
            watchers[p]?.cancel()
            watchers[p] = nil
        }
        if resultsMode { return }
        let now = Date()
        for p in start where p != path {
            guard let node = node(forPath: p), node.children != nil, table.isItemExpanded(node) else { continue }
            // Back on screen without a watch: listed again (and watched when listed - applyChildren).
            if let t = listedAt[p], now.timeIntervalSince(t) < 10 { watch(p); continue }
            loadChildren(node)
        }
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        // 0.17.4: with Glass behind the lists the table and its scroll view draw no background.
        let glass = Finish.contentGlass > 0
        if glass { Finish.glassTables.add(table) } else { Finish.glassTables.remove(table) }
        table.backgroundColor = glass ? .clear : tm.background
        table.rowHeight = tm.rowHeight
        scroll.backgroundColor = tm.background
        scroll.drawsBackground = !glass
        scroll.scrollerKnobStyle = tm.theme.dark ? .light : .dark
        scroll.verticalScroller?.needsDisplay = true
        cornerFill.fillColor = tm.sidebar
        updateHeaderArrows()
        table.headerView?.needsDisplay = true
        table.reloadData()
    }

    /// The width a side column should have: the user's last drag of it (any pane), else its default.
    /// Date columns are at least wide enough for "2026-12-13" (alpha.165).
    static func chosenWidth(_ id: String) -> CGFloat {
        guard let def = columns.first(where: { $0.id == id }) else { return 80 }
        var w = def.width
        if let saved = Prefs.columnWidths[id], saved >= 40 { w = CGFloat(saved) }
        if ["modified", "created", "added"].contains(id) { w = max(w, 80) }
        return max(def.minWidth, w)
    }

    /// Fit the columns to the current width (Name takes the rest).
    /// alpha.165 (user: column widths "sometimes unpredictable" with splits, searches and window sizes): every
    /// side column is put back to the width the user chose, and only Name changes. Before, AppKit's own fitting
    /// shrank side columns in narrow panes, and that automatic shrink was saved as the user's width for every
    /// pane opened later. Too narrow for all: Name stops at its minimum and the list scrolls sideways.
    func fitColumns() {
        guard let name = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) else { return }
        fitting = true
        defer { fitting = false }
        var others: CGFloat = 0
        for c in table.tableColumns where c.identifier.rawValue != "name" {
            let w = FileListController.chosenWidth(c.identifier.rawValue)
            if c.width != w { c.width = w }
            if !c.isHidden { others += w + table.intercellSpacing.width }
        }
        let avail = scroll.contentView.bounds.width
        guard avail > 50 else { return }        // not laid out yet: finishLayout fits again
        let w = max(name.minWidth, floor(avail - others - table.intercellSpacing.width))
        if abs(name.width - w) >= 1 { name.width = w }
    }
    @objc private func clipResized(_ n: Notification) {
        if !fitting { fitColumns() }
    }
    static let columnWidthsChanged = Notification.Name("PhotoLabColumnWidthsChanged")
    @objc private func announceWidths() {
        NotificationCenter.default.post(name: FileListController.columnWidthsChanged, object: self)
    }
    @objc private func widthsChangedElsewhere(_ n: Notification) {
        if (n.object as AnyObject?) !== self { fitColumns() }
    }
    /// True while fitColumns sets widths (those are not the user's).
    private var fitting = false

    // MARK: Columns

    var visibleColumnIDs: Set<String> {
        var v = Set(Prefs.visibleColumns)
        if resultsMode && !virtualFolder { v.insert("folder") } else { v.remove("folder") }
        if resultsMode && showMatchColumn { v.insert("match") } else { v.remove("match") }
        return v
    }

    private func applyVisibleColumns() {
        let visible = visibleColumnIDs
        for c in table.tableColumns where c.identifier.rawValue != "name" {
            c.isHidden = !visible.contains(c.identifier.rawValue)
        }
        if let menu = table.headerView?.menu {
            for mi in menu.items {
                if let id = mi.representedObject as? String { mi.state = visible.contains(id) ? .on : .off }
            }
        }
        fitColumns()
    }

    @objc func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setColumn(id, visible: !Prefs.visibleColumns.contains(id))
    }

    func setColumn(_ id: String, visible: Bool) {
        var v = Prefs.visibleColumns.filter { $0 != id }
        if visible { v.append(id) }
        Prefs.visibleColumns = v
        applyVisibleColumns()
        if id == "added" && visible { reload(showHidden: Prefs.showHidden) }
    }

    private func updateHeaderArrows() {
        for c in table.tableColumns {
            guard let h = c.headerCell as? ThemedHeaderCell else { continue }
            let key = FileListController.columns.first { $0.id == c.identifier.rawValue }?.sortKey
            h.sortAscending = (key != nil && key == spec.column) ? spec.ascending : nil
        }
        table.headerView?.needsDisplay = true
    }

    /// Date Added costs one extra lookup per item, so it is only read when shown or sorted on.
    private var needsAddedDates: Bool {
        return Prefs.visibleColumns.contains("added") || spec.column == .added
    }

    // MARK: Sorting

    /// The sort to use right now (read on the main thread, then handed to background work).
    private var currentSort: SortSpec {
        return SortSpec(column: spec.column, ascending: spec.ascending, foldersFirst: Prefs.foldersFirst)
    }

    private func sortedNodes(_ entries: [FileEntry], parent: FileNode?, sort: SortSpec) -> [FileNode] {
        if groupSets {
            let rows = FileSets.rows(entries)
            var members: [String: [FileEntry]] = [:]
            for r in rows where !r.members.isEmpty { members[r.entry.path] = r.members }
            return Listing.sorted(rows.map { $0.entry }, by: sort, kindOf: KindCache.shared.kind).map { e in
                let n = FileNode(e, parent: parent)
                if let m = members[e.path] { n.members = m }
                return n
            }
        }
        return Listing.sorted(entries, by: sort, kindOf: KindCache.shared.kind).map { FileNode($0, parent: parent) }
    }

    /// alpha.102: Remember Last Sorting Method - the order last chosen in this folder, else by name.
    private var applyingFolderSort = false
    private func applyFolderSort(_ folder: String) {
        var col = SortColumn.name, asc = true
        if let (k, a) = Prefs.folderSort(folder, thumbnails: false), let c = SortColumn(rawValue: k) { col = c; asc = a }
        if spec.column == col && spec.ascending == asc { return }
        spec.column = col
        spec.ascending = asc
        applyingFolderSort = true
        table.sortDescriptors = [NSSortDescriptor(key: col.rawValue, ascending: asc)]
        applyingFolderSort = false
    }

    func setSort(_ column: SortColumn, ascending: Bool) {
        table.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: ascending)]
    }

    /// Re-sort everything loaded (all levels), keeping selection and expansion.
    func resort() {
        if keepsServerOrder { return }          // alpha.138: Elvis orders its own lists
        let keep = selectedPaths()
        spec.foldersFirst = Prefs.foldersFirst
        let s = spec
        func sortLevel(_ nodes: [FileNode]) -> [FileNode] {
            let entries = Listing.sorted(nodes.map { $0.entry }, by: s, kindOf: KindCache.shared.kind)
            var byPath: [String: FileNode] = [:]
            for n in nodes { byPath[n.path] = n }
            return entries.compactMap { byPath[$0.path] }
        }
        func walk(_ n: FileNode) {
            if let c = n.children {
                n.children = sortLevel(c)
                filterCache.removeAll()
                for x in n.children ?? [] { walk(x) }
            }
        }
        retire(roots)
        roots = sortLevel(roots)
        for r in roots { walk(r) }
        table.reloadData()
        restoreExpansion(roots)
        select(paths: keep, scroll: true)
        updateHeaderArrows()
        if spec.column == .added && !resultsMode { reload(showHidden: Prefs.showHidden) }
    }

    // MARK: Loading a folder

    /// Load a folder. `select` = names in that folder to select afterwards.
    func load(_ newPath: String, select: [String] = [], showHidden: Bool) {
        load(newPath, selectPaths: select.map { Paths.join(newPath, $0) }, showHidden: showHidden)
    }

    /// 0.17.6: items that should be selected but aren't in the list yet - e.g. the item just renamed
    /// inside an open subfolder (its folder is read again a moment later), or while a newer reload
    /// started before the one that selects it had finished. Selected as soon as they show up.
    private var wantSelected: [String] = []
    private var wantSelectedUntil = Date.distantPast
    /// The selection a load in progress will make (a reload started meanwhile keeps it).
    private var pendingSelect: [String] = []

    /// alpha.81 (user: coming back to a tab read the folder again): `kept` is what the tab showed when it
    /// was left - shown at once, nothing read; then `check`: .full = the whole folder read again in the
    /// background (Auto rescan, or its watcher reported a change while the tab was away), .none = not at all
    /// (Cmd-R does it). alpha.82: the folder-date check is gone - SMB clients don't see a share folder's
    /// date change (user).
    func load(_ newPath: String, selectPaths: [String], showHidden: Bool, kept: KeptListing? = nil, check: KeptCheck = .full) {
        virtualPaging = nil
        if newPath != path { wantSelected = []; pendingSelect = [] }
        if newPath != path && Prefs.rememberSort { applyFolderSort(newPath) }
        // alpha.80 (P13): the combo window's empty contact sheet - nothing to read or watch.
        if newPath == BrowserPane.emptySheet {
            loadVirtual(newPath, selectPaths: [], source: EmptySheetSource.shared)
            return
        }
        if let v = FileListController.virtualSource, v.handles(newPath) {
            loadVirtual(newPath, selectPaths: selectPaths, source: v)
            return
        }
        if resultsMode {
            resultsMode = false
            scoreResults = false
            virtualFolder = false
            applyVisibleColumns()
        }
        token += 1
        let myToken = token
        let samePath = newPath == path
        path = newPath
        loading = true
        TagWatcher.shared.watch(owner: self, folder: newPath)
        if !samePath {
            retire(roots)
            roots = []
            expandedPaths.removeAll()
            recursiveRoots.removeAll()
            recursiveCount = 0
            folderSizeCache.removeAll()
            sizeGeneration.value += 1
            sizeQueue.cancelAllOperations()
            result = FolderReadResult()
            stopWatching()
            falseAlarms.removeAll()
            watchPaused.removeAll()
            table.reloadData()
            table.scrollToTop()   // a new folder starts at its first row, never with old scroll left over
        }
        let wantAdded = needsAddedDates
        let sort = currentSort
        let started = Date()
        var firstBatchShown = false
        var keepSelection = selectPaths.isEmpty && samePath ? selectedPaths() : selectPaths
        if selectPaths.isEmpty && samePath && !pendingSelect.isEmpty {
            // A reload (e.g. the folder watcher) started before the load that selects the renamed item
            // finished: keep that item's selection, not the old name's.
            keepSelection = pendingSelect
        }
        if !selectPaths.isEmpty { pendingSelect = selectPaths }
        // Network shares: going back into a folder read in the last couple of minutes reuses that
        // listing when the folder itself is unchanged (one request instead of reading every item).
        // Never for a reload of the same folder (Refresh, changes): those always read the server.
        // 0.17.1: also with the Date Added column on (it used to switch the snapshot off).
        let useCache = !samePath && ListingCache.lifetime > 0 && VolumeRegistry.shared.treatAsNetwork(newPath)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let me = self else { return }
            if let k = kept {
                let nodes = me.sortedNodes(k.result.entries, parent: nil, sort: sort)
                DispatchQueue.main.async {
                    guard me.token == myToken else { return }
                    me.finishLoad(newPath, r: k.result, nodes: nodes, ms: 0, samePath: samePath, keepSelection: keepSelection,
                                  selectPaths: selectPaths, stamp: k.stamp)
                    Log.shared?.info("Listed \(newPath) from the tab's memory (\(nodes.count) items); check: \(check)")
                    switch check {
                    case .none: break
                    case .full: me.revalidate(newPath, cached: k.result, token: myToken, includeHidden: showHidden, sort: sort, wantAdded: wantAdded)
                    }
                }
                return
            }
            // alpha.81: the folder's own date, taken before reading (a change during the read is seen next time).
            var se: Int32 = 0
            let folderInfo: StatInfo? = Sys.statInfo(newPath, &se)
            if useCache, let cached = ListingCache.shared.peek(newPath, includeHidden: showHidden) {
                // Shown at once from memory (no request to the server); then read again in the background.
                let nodes = me.sortedNodes(cached.entries, parent: nil, sort: sort)
                Log.shared?.debug("Listing of \(newPath) shown from memory (\(nodes.count) items); checking the server in the background")
                DispatchQueue.main.async {
                    guard me.token == myToken else { return }
                    me.finishLoad(newPath, r: cached, nodes: nodes, ms: 0, samePath: samePath, keepSelection: keepSelection, selectPaths: selectPaths, stamp: nil)
                    me.revalidate(newPath, cached: cached, token: myToken, includeHidden: showHidden, sort: sort, wantAdded: wantAdded)
                }
                return
            }
            let r = DirectoryReader.read(newPath, includeHidden: showHidden, batchSize: 1000, batch: { batch in
                if firstBatchShown || samePath { return }
                firstBatchShown = true
                let part = me.sortedNodes(batch, parent: nil, sort: sort)
                DispatchQueue.main.async {
                    guard me.token == myToken, me.loading else { return }
                    me.retire(me.roots)
                    me.roots = part
                    me.table.reloadData()
                    if me.pendingScrollY == nil { me.table.scrollToTop() }
                    me.onLoaded?()
                }
            }, isCancelled: { [weak self] in
                guard let s = self else { return true }
                return s.currentToken.value != myToken
            }, addedDate: wantAdded ? { p in DateAdded.get(p) } : nil)
            let nodes = me.sortedNodes(r.entries, parent: nil, sort: sort)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if VolumeRegistry.shared.treatAsNetwork(newPath) && ListingCache.lifetime > 0 {
                var e: Int32 = 0
                if let fi = folderInfo ?? Sys.statInfo(newPath, &e) {
                    ListingCache.shared.put(newPath, includeHidden: showHidden, folderInfo: fi, result: r)
                }
            }
            DispatchQueue.main.async {
                guard me.token == myToken else { return }
                me.finishLoad(newPath, r: r, nodes: nodes, ms: ms, samePath: samePath, keepSelection: keepSelection, selectPaths: selectPaths, stamp: folderInfo)
            }
        }
    }

    /// alpha.81: the folder's date (+ inode) when its listing shown now was read; nil when not known.
    private(set) var folderStamp: StatInfo?

    /// What a tab keeps when it is left (Contact Sheet): the listing shown, nothing for search results.
    var keptListing: KeptListing? {
        guard !resultsMode, !loading, !path.isEmpty, result.folderError == nil, !result.cancelled else { return nil }
        var r = result
        r.entries = rootEntries          // as shown now (items moved away already left)
        return KeptListing(path: path, result: r, stamp: folderStamp)
    }

    private func finishLoad(_ newPath: String, r: FolderReadResult, nodes: [FileNode], ms: Int, samePath: Bool,
                            keepSelection: [String], selectPaths: [String], stamp: StatInfo?) {
        let me = self
        me.folderStamp = stamp
        let firstVisible = samePath ? me.table.rows(in: me.table.visibleRect).location : 0
        let oldY = me.scrollY
        // alpha.122 (user: folders closed and opened again after every copy, move or rename): open folders
        // keep what they showed until their own new listing is in (no collapse, no "Loading..." row).
        if samePath { me.adoptChildren(from: me.roots, into: nodes) }
        me.result = r
        me.retire(me.roots)
        me.applyCachedSizes(nodes)
        TagCache.shared.clear()
        me.roots = nodes
        me.loading = false
        me.loadMillis = ms
        me.table.reloadData()
        me.restoreExpansion(nodes)
        if let y = me.pendingScrollY {
            // Coming back to a folder: the same scroll position as when it was left.
            me.pendingScrollY = nil
            me.select(paths: keepSelection, scroll: false)
            me.scrollTo(y: y)
        } else {
            me.select(paths: keepSelection, scroll: !selectPaths.isEmpty)
        }
        me.pendingSelect = []
        me.rememberMissing(keepSelection)
        if me.restoredScroll {
            me.restoredScroll = false
        } else if samePath && selectPaths.isEmpty && firstVisible > 0 && firstVisible < me.table.numberOfRows {
            me.scrollTo(y: oldY)   // alpha.122: exactly where it was (the open folders' rows are all there)
        } else if !samePath && keepSelection.isEmpty && me.table.numberOfRows > 0 {
            me.table.scrollToTop()
        }
        me.watch(newPath)
        me.queueFolderSizes(nodes)
        me.onLoaded?()
        Log.shared?.info("Listed \(newPath): \(nodes.count) items in \(ms) ms" +
            (r.problems.isEmpty ? "" : ", \(r.problems.count) unreadable") +
            (r.folderError == nil ? "" : ", folder error \(r.folderError!.code) \(r.folderError!.reason)"))
    }

    /// After showing a remembered listing: read the folder again in the background and update the list
    /// in place (selection and scroll kept) only if something changed.
    private func revalidate(_ p: String, cached: FolderReadResult, token myToken: Int, includeHidden: Bool, sort: SortSpec, wantAdded: Bool) {
        DispatchQueue.main.async { [weak self] in self?.onBackgroundCheck?(true) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { DispatchQueue.main.async { [weak self] in self?.onBackgroundCheck?(false) } }
            guard let me = self, me.currentToken.value == myToken else { return }
            let started = Date()
            var e: Int32 = 0
            let fi = Sys.statInfo(p, &e)          // alpha.81: before reading (see load)
            let fresh = DirectoryReader.read(p, includeHidden: includeHidden, addedDate: wantAdded ? { x in DateAdded.get(x) } : nil)
            if let fi = fi, VolumeRegistry.shared.treatAsNetwork(p) { ListingCache.shared.put(p, includeHidden: includeHidden, folderInfo: fi, result: fresh) }
            if ListingCache.sameListing(fresh, cached) {
                Log.shared?.debug("Background check of \(p): unchanged")
                DispatchQueue.main.async { if me.token == myToken && me.path == p { me.folderStamp = fi } }
                return
            }
            let nodes = me.sortedNodes(fresh.entries, parent: nil, sort: sort)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            DispatchQueue.main.async {
                guard me.token == myToken, me.path == p else { return }
                Log.shared?.info("Background check of \(p): changed on the server, list updated")
                me.finishLoad(p, r: fresh, nodes: nodes, ms: ms, samePath: true, keepSelection: me.selectedPaths(), selectPaths: [], stamp: fi)
            }
        }
    }

    /// A network share went away: show nothing (the pane explains why) and stop reading and watching.
    func showUnavailable() {
        token += 1
        loading = false
        retire(roots)
        roots = []
        result = FolderReadResult()
        stopWatching()
        sizeQueue.cancelAllOperations()
        sizeGeneration.value += 1
        table.reloadData()
    }

    func reload(showHidden: Bool) {
        if (resultsMode && !virtualFolder) || path.isEmpty { return }
        load(path, selectPaths: [], showHidden: showHidden)
    }

    // MARK: Expanding folders in place

    private func isExpandable(_ n: FileNode) -> Bool {
        // 1.0.0-alpha.26 (user): Archives folders open in place too (their contents come from the index).
        if resultsMode && !virtualFolder { return false }
        if !n.entry.isFolderLike { return false }
        if n.entry.ext == "app" || KindCache.shared.isPackage(n.entry) { return false }
        return true
    }

    private func loadChildren(_ node: FileNode) {
        if node.loading { return }
        node.loading = true
        let p = node.path
        let hidden = Prefs.showHidden
        let wantAdded = needsAddedDates
        let sort = currentSort
        let myToken = token
        // 1.0.0-alpha.26: an Archives folder: its contents from the index (or the Mac sharing it).
        if let v = FileListController.virtualSource, v.handles(p) {
            v.list(p) { [weak self] entries, _ in
                let handed = FileListController.virtualHandOver        // alpha.167: this folder's own pager (Elvis)
                guard let me = self, me.token == myToken else { node.loading = false; return }
                let kids = me.sortedNodes(entries, parent: node, sort: sort)
                node.pager = handed
                node.pagerBusy = false
                me.applyChildren(node, p, kids: kids, r: FolderReadResult())
                DispatchQueue.main.async { me.checkNodePaging() }
            }
            return
        }
        let network = ListingCache.lifetime > 0 && VolumeRegistry.shared.treatAsNetwork(p)
        childQueue.addOperation { [weak self] in
            guard let me = self, me.currentToken.value == myToken else { return }
            // Network share: show the remembered listing at once, then read again in the background.
            let remembered = network ? ListingCache.shared.peek(p, includeHidden: hidden) : nil
            if let cached = remembered {
                let kids = me.sortedNodes(cached.entries, parent: node, sort: sort)
                DispatchQueue.main.async {
                    guard me.token == myToken else { return }
                    me.applyChildren(node, p, kids: kids, r: cached)
                    node.loading = true   // still being checked
                    me.onBackgroundCheck?(true)
                }
            }
            defer { if remembered != nil { DispatchQueue.main.async { me.onBackgroundCheck?(false) } } }
            let r = DirectoryReader.read(p, includeHidden: hidden, addedDate: wantAdded ? { x in DateAdded.get(x) } : nil)
            if network {
                var e: Int32 = 0
                if let fi = Sys.statInfo(p, &e) { ListingCache.shared.put(p, includeHidden: hidden, folderInfo: fi, result: r) }
            }
            if let cached = remembered, ListingCache.sameListing(cached, r) {
                DispatchQueue.main.async { node.loading = false }
                return
            }
            let kids = me.sortedNodes(r.entries, parent: node, sort: sort)
            DispatchQueue.main.async {
                guard me.token == myToken else { return }
                me.applyChildren(node, p, kids: kids, r: r)
            }
        }
    }

    private func applyChildren(_ node: FileNode, _ p: String, kids: [FileNode], r: FolderReadResult) {
        let me = self
        let keep = me.selectedPaths() + (Date() < me.wantSelectedUntil ? me.wantSelected : [])
        node.loading = false
        me.adoptChildren(from: node.children, into: kids)   // alpha.122: open subfolders stay open, no flicker
        me.retire(node.children)
        me.applyCachedSizes(kids)
        node.children = kids
        filterCache.removeAll()
        node.error = r.folderError
        me.table.reloadItem(node, reloadChildren: true)
        me.onRowsChanged?()
        if me.expandedPaths.contains(p) { me.expandSafely(node) }
        me.restoreExpansion(kids)
        me.continueRecursiveExpansion(kids)
        let wantedBefore = Date() < me.wantSelectedUntil ? me.wantSelected : []
        me.select(paths: keep, scroll: false)
        if let found = wantedBefore.first(where: { me.selectedPaths().contains($0) }), let fn = me.node(forPath: found) {
            let r = me.table.row(forItem: fn)
            if r >= 0 { me.table.scrollRowToVisible(r) }
        }
        if Date() < me.dragReopenUntil { DispatchQueue.main.async { me.reopenDragStartFolders() } }   // alpha.71
        me.rememberMissing(keep)
        me.listedAt[p] = Date()
        if me.listedAt.count > 500 { me.listedAt = me.listedAt.filter { Date().timeIntervalSince($0.value) < 10 } }
        me.watch(p)
        me.viewport?.setNeedsUpdate()
        me.queueFolderSizes(kids)
        if let fe = r.folderError {
            Log.shared?.warn("Could not open folder \(p): \(fe.reason) (code \(fe.code))")
        }
        me.onLoaded?()
    }

    /// Re-open folders that were expanded before a reload.
    private func restoreExpansion(_ nodes: [FileNode]) {
        if expandedPaths.isEmpty { return }
        for n in nodes where expandedPaths.contains(n.path) && isExpandable(n) {
            if n.children == nil {
                loadChildren(n)
            } else {
                expandSafely(n)
                restoreExpansion(n.children ?? [])
                // alpha.122: children kept from before the reload - read the folder again, updated in place
                if n.needsRefresh { n.needsRefresh = false; loadChildren(n) }
            }
        }
    }

    /// alpha.122 (user): a reload makes new rows; an open folder's new row takes the old row's children
    /// (same path), so it opens again at once with what it showed, and is read again in the background
    /// (applyChildren swaps the new listing in, its own open subfolders kept the same way).
    private func adoptChildren(from old: [FileNode]?, into new: [FileNode]) {
        guard let old = old, !old.isEmpty, !expandedPaths.isEmpty else { return }
        var byPath: [String: FileNode] = [:]
        for o in old where o.children != nil && expandedPaths.contains(o.path) { byPath[o.path] = o }
        if byPath.isEmpty { return }
        for n in new where n.children == nil {
            guard let o = byPath[n.path], let kids = o.children, n.entry.isFolderLike else { continue }
            for k in kids { k.parent = n }
            n.children = kids
            n.error = o.error
            n.needsRefresh = true
        }
    }

    // CRASH FIX (0.10.3): macOS stops the app ("should not be expanded already") if a folder row is told
    // to expand while it is already expanding. That happened when Find re-opened folders after a reload
    // while Option was held (e.g. right after an Option-drag copy): the re-open was taken for an
    // Option-click "open all subfolders", which expanded the same row again from inside its own expansion.
    // Now: every expansion Find makes itself goes through expandSafely (never a row that is expanded or
    // expanding, and Option is ignored), and nothing is expanded from inside another row's expansion.
    private var internalExpansions = 0
    private var expandingNow = Set<ObjectIdentifier>()
    /// Last time files were dragged over this list. While dragging, macOS opens a folder you hover over;
    /// Option then means "copy", never "open all subfolders".
    private var lastDropHover = Date.distantPast
    /// alpha.28: folders opened by hovering a drag over them (closed again after the drag).
    private var dragOpened = Set<String>()
    private var dragCleanupPending = false

    private func scheduleDragCleanup() {
        if dragCleanupPending { return }
        dragCleanupPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let s = self else { return }
            s.dragCleanupPending = false
            // Still dragging over the list: look again shortly.
            if Date().timeIntervalSince(s.lastDropHover) < 0.4 && NSEvent.pressedMouseButtons & 1 != 0 { s.scheduleDragCleanup(); return }
            s.closeDragOpened()
        }
    }

    /// alpha.71 (user: dropping onto an expanded folder's own row collapsed it): the folders open when the
    /// drag started are open again after it - whatever the list did to the row while it was hovered.
    private var dragStartOpen = Set<String>()
    /// After a drop, for a while (the copy and the folder's reload can take time - between panes and
    /// windows it is the reload after the transfer), a folder from dragStartOpen that closes is opened again.
    private var dragReopenUntil = Date.distantPast

    private func openFolderPaths() -> Set<String> {
        var out = Set<String>()
        for p in expandedPaths { if let n = node(forPath: p), table.isItemExpanded(n) { out.insert(p) } }
        return out
    }

    private func reopenDragStartFolders() {
        if Date() > dragReopenUntil && Date().timeIntervalSince(lastDropHover) > 2 { dragStartOpen.removeAll(); return }
        for p in dragStartOpen.sorted(by: { $0.count < $1.count }) {
            guard let n = node(forPath: p), !table.isItemExpanded(n), isExpandable(n) else { continue }
            Log.shared?.info("DROP-T re-opening a folder that was open before the drag")
            expandedPaths.insert(p)
            if n.children == nil { loadChildren(n) } else { expandSafely(n) }
        }
    }

    private func closeDragOpened() {
        if !dragStartOpen.isEmpty { dragReopenUntil = Date().addingTimeInterval(30) }
        reopenDragStartFolders()
        // and again after the drop's own reloads of the folder
        for delay in [0.5, 1.2, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.reopenDragStartFolders() }
        }
        let paths = dragOpened.subtracting(dragStartOpen)
        dragOpened.removeAll()
        for p in paths.sorted(by: { $0.count > $1.count }) {
            if let n = node(forPath: p), table.isItemExpanded(n) {
                Log.shared?.info("DROP-T closing a folder the drag opened")
                table.collapseItem(n)
                expandedPaths.remove(p)
            }
        }
    }

    /// alpha.31: take moved-away items off the list (and the thumbnails) at once, without reading the
    /// folder - on a share that reload takes seconds, and the moved pictures stayed until it was done.
    /// Returns how many rows went. A set row goes only when all of its members went.
    @discardableResult
    func dropMoved(_ gone: Set<String>) -> Int {
        // alpha.41: also in results (Photography mode with Subfolders on, search results).
        if virtualFolder || gone.isEmpty { return 0 }
        let isGone: (FileNode) -> Bool = { n in
            gone.contains(n.entry.path) && !n.members.contains(where: { !gone.contains($0.path) })
        }
        let removed = roots.filter(isGone)
        if removed.isEmpty { return 0 }
        let sel = selectedPaths().filter { !gone.contains($0) }
        retire(removed)
        roots = roots.filter { !isGone($0) }
        table.reloadData()
        select(paths: sel, scroll: false)
        onRowsChanged?()
        return removed.count
    }

    /// alpha.38 (user): a renamed folder keeps its open/closed state (and so do the folders inside it).
    func carryExpansion(from old: String, to new: String) {
        let prefix = old + "/"
        var moved: [String] = []
        for p in expandedPaths where p == old || p.hasPrefix(prefix) { moved.append(p) }
        for p in moved {
            expandedPaths.remove(p)
            expandedPaths.insert(new + String(p.dropFirst(old.count)))
        }
    }

    /// alpha.73 (New Folder Inside, named in place): open `dir`'s row in this list (it stays open), read it
    /// again, and hand back the new item's entry once its row is there (nil if it never shows, ~5 s).
    func revealNewChild(_ child: String, in dir: String, then: @escaping (FileEntry?) -> Void) {
        guard let parent = node(forPath: dir), isExpandable(parent) else { then(nil); return }
        expandedPaths.insert(dir)
        if parent.children == nil || !table.isItemExpanded(parent) {
            if parent.children == nil { loadChildren(parent) } else { expandSafely(parent); loadChildren(parent) }
        } else {
            loadChildren(parent)
        }
        waitForRow(child, tries: 0, then: then)
    }

    private func waitForRow(_ child: String, tries: Int, then: @escaping (FileEntry?) -> Void) {
        if let n = node(forPath: child), table.row(forItem: n) >= 0 { then(n.entry); return }
        if tries > 50 { then(nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let s = self else { then(nil); return }
            s.waitForRow(child, tries: tries + 1, then: then)
        }
    }

    /// alpha.28: of these paths, the ones that show without opening a folder (top level, or in a
    /// folder that is open now) - so selecting moved items never opens their folder.
    func shownWithoutOpening(_ paths: [String]) -> [String] {
        return paths.filter { p in
            let parent = Paths.parent(p)
            if parent == path { return true }
            guard let n = node(forPath: parent) else { return false }
            return table.isItemExpanded(n) && !dragOpened.contains(parent)
        }
    }

    /// Expand a row from code. Does nothing if it is already expanded or being expanded.
    private func expandSafely(_ n: FileNode) {
        let id = ObjectIdentifier(n)
        if expandingNow.contains(id) || table.isItemExpanded(n) { return }
        expandingNow.insert(id)
        internalExpansions += 1
        table.expandItem(n)
        internalExpansions -= 1
        expandingNow.remove(id)
    }

    /// alpha.96 (user: "dragging items into a collapsed folder from another pane expands it - keep it as it
    /// was"): a folder is never opened by a drag hovering over it. A drop on a closed folder's row still goes
    /// into it; the folder stays closed (and an open one stays open, see dragStartOpen).
    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        if internalExpansions > 0 { return true }
        let hovering = Date().timeIntervalSince(lastDropHover) < 0.5 && NSEvent.pressedMouseButtons & 1 != 0
        if hovering, let n = item as? FileNode, !expandedPaths.contains(n.path) { return false }
        return true
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        let wasOpen = expandedPaths.contains(node.path)
        expandedPaths.insert(node.path)
        let byUser = internalExpansions == 0
        let duringDrag = Date().timeIntervalSince(lastDropHover) < 1.5
        // 1.0.0-alpha.28 (user): a folder that opened by itself while something was dragged over it
        // closes again when the drag is over (it keeps the state it had).
        // alpha.71 (user: an expanded folder collapsed after a drop into it): only while the mouse button
        // is still down (a drag really in progress) and only a folder that was closed before - the
        // folder's own reload right after the drop re-opens its row, and that was taken for a drag-open.
        let dragging = duringDrag && NSEvent.pressedMouseButtons & 1 != 0
        if byUser && dragging && !wasOpen {
            dragOpened.insert(node.path); scheduleDragCleanup()
            Log.shared?.info("DROP-T a folder opened while dragging over it (closes again after the drag)")
        }
        // Option-click on a triangle (or Option-Right) opens every subfolder too, like Finder.
        // Only for an expansion the user made; never for Find re-opening folders after a reload.
        if byUser && !duringDrag && !wasOpen && NSEvent.modifierFlags.contains(.option) && !isUnderRecursive(node.path) {
            recursiveRoots.insert(node.path)
            recursiveCount = 0
            if node.children == nil {
                loadChildren(node)
            } else {
                // This row is expanding right now: open its subfolders after it has finished.
                let kids = node.children ?? []
                DispatchQueue.main.async { [weak self] in self?.continueRecursiveExpansion(kids) }
            }
            return
        }
        if node.children == nil {
            loadChildren(node)
        } else if byUser && isUnderRecursive(node.path) {
            let kids = node.children ?? []
            DispatchQueue.main.async { [weak self] in self?.continueRecursiveExpansion(kids) }
        }
    }

    // MARK: Option: expand / collapse all subfolders

    private func isUnderRecursive(_ p: String) -> Bool {
        for r in recursiveRoots where Paths.isInside(p, root: r) { return true }
        return false
    }

    private func beginRecursive(_ node: FileNode) {
        recursiveRoots.insert(node.path)
        recursiveCount = 0
        expandedPaths.insert(node.path)
        if node.children == nil {
            loadChildren(node)
        } else {
            expandSafely(node)
            continueRecursiveExpansion(node.children ?? [])
        }
    }

    /// Expand the folder children of a folder that is being opened with Option.
    private func continueRecursiveExpansion(_ kids: [FileNode]) {
        guard let first = kids.first, let parent = first.parent, isUnderRecursive(parent.path) else { return }
        for k in kids where isExpandable(k) {
            if k.entry.kind == .symlink { continue } // never follow links when opening everything
            if recursiveCount >= FileListController.recursiveLimit {
                Log.shared?.warn("Open all subfolders stopped at \(FileListController.recursiveLimit) folders")
                return
            }
            recursiveCount += 1
            expandedPaths.insert(k.path)
            if k.children == nil {
                loadChildren(k)
            } else {
                expandSafely(k)
            }
        }
    }

    /// Option-Right on the selection.
    func expandSelectedRecursively() {
        for n in selectedNodes() where isExpandable(n) { beginRecursive(n) }
    }

    /// Option-Left on the selection: close the folder and everything inside it.
    func collapseSelectedRecursively() {
        for n in selectedNodes() where table.isItemExpanded(n) {
            recursiveRoots = recursiveRoots.filter { !Paths.isInside($0, root: n.path) }
            table.collapseItem(n, collapseChildren: true)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        onRowsChanged?()
        DispatchQueue.main.async { [weak self] in self?.checkNodePaging() }      // alpha.167: its last row may be in view
    }

    /// alpha.167 (user: in the tree, paging by the scroll bar left a folder at the top cut at 200): each expanded
    /// virtual folder loads its next page when its own last row is in view (or within a screen below it) - never
    /// because of where the scroll bar is. The top level of the list goes the same way (Elvis.checkMore).
    func checkNodePaging() {
        guard let load = FileListController.virtualPageLoader, !scroll.isHidden, scroll.window != nil else { return }
        var vis = table.visibleRect
        vis.size.height += vis.height * FileListController.pagePrefetch
        let rows = table.rows(in: vis)
        guard rows.length > 0 else { return }
        for r in rows.location..<(rows.location + rows.length) {
            guard let n = table.item(atRow: r) as? FileNode, let parent = n.parent, let pg = parent.pager, !parent.pagerBusy,
                  let kids = parent.children, kids.last === n, table.isItemExpanded(parent) else { continue }
            parent.pagerBusy = true
            let myToken = token
            load(pg) { [weak self] entries, more in
                parent.pagerBusy = false
                guard let me = self, me.token == myToken else { return }
                guard let got = entries else { parent.pager = nil; return }       // failed: not tried again until read again
                if !more { parent.pager = nil }
                let add = got.map { FileNode($0, parent: parent) }
                me.applyCachedSizes(add)
                parent.children = (parent.children ?? []) + add
                me.filterCache.removeAll()
                me.table.reloadItem(parent, reloadChildren: true)
                me.onRowsChanged?()
                DispatchQueue.main.async { me.checkNodePaging() }
            }
        }
    }

    /// alpha.167: whether the list's last top-level row is in view (or within a screen below it).
    var lastTopRowNear: Bool {
        guard !scroll.isHidden, let last = roots.last else { return false }
        let r = table.row(forItem: last)
        guard r >= 0 else { return false }
        let vis = table.visibleRect
        return table.rect(ofRow: r).minY <= vis.maxY + vis.height * FileListController.pagePrefetch
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        defer { onRowsChanged?() }
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        // alpha.71: closed after a drop - by the user (a click or key in this list, not during the drag
        // itself): it stays closed; otherwise it is opened again (reopenDragStartFolders).
        if dragStartOpen.contains(node.path) {
            let ev = NSApp.currentEvent
            let userAction = Date().timeIntervalSince(lastDropHover) > 2 && ev?.window === table.window
                && [.leftMouseDown, .leftMouseUp, .keyDown].contains(ev?.type ?? .applicationDefined)
            if userAction { dragStartOpen.remove(node.path) }
            else if Date() < dragReopenUntil || Date().timeIntervalSince(lastDropHover) < 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reopenDragStartFolders() }
            }
        }
        expandedPaths.remove(node.path)
        recursiveRoots = recursiveRoots.filter { !Paths.isInside($0, root: node.path) }
        // Forget the contents so the next expand reads the folder fresh; stop watching it and below.
        var closed = Set<String>()
        for p in Array(watchers.keys) where Paths.isInside(p, root: node.path) {
            watchers[p]?.cancel()
            watchers[p] = nil
            closed.insert(p)
        }
        viewport?.forget(closed)
        for p in Array(expandedPaths) where Paths.isInside(p, root: node.path) { expandedPaths.remove(p) }
        retire(node.children)
        node.children = nil
        filterCache.removeAll()
        table.reloadItem(node, reloadChildren: true)
    }

    // MARK: Watching for changes

    /// A delete/rename event is only a hint: network shares send them for ordinary changes.
    /// The folder is checked on disk (FolderWatchCheck) before Find ever leaves it.
    private func watch(_ p: String) {
        if watchers[p] != nil || watchPaused.contains(p) || watchOpening.contains(p) { return }
        if watchers.count >= 64 { return }
        // alpha.89: within the app's watch budget (per share: Apple's SMB client has a limit for all apps).
        let net = VolumeRegistry.shared.treatAsNetwork(p)
        if !WatchBudget.shared.take(p, network: net) {
            Log.shared?.debug("W-WATCH-1 folder not watched (watch limit reached)")
            return
        }
        if net {
            // On a share, opening the folder is a request to the server: never on the main thread.
            watchOpening.insert(p)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let identity = FolderIdentity.of(p)
                let fd = open(p, O_EVTONLY)
                DispatchQueue.main.async {
                    self?.watchOpening.remove(p)
                    guard fd >= 0 else { WatchBudget.shared.give(p, network: true); return }
                    guard let s = self, s.watchers[p] == nil, !s.resultsMode, s.path == p || s.expandedPaths.contains(p) else {
                        // the pane moved on meanwhile: no watcher for a folder that isn't shown (closed off
                        // the main thread - on a share it is a request too)
                        FileListController.networkWatchQueue.async { close(fd); WatchBudget.shared.give(p, network: true) }
                        return
                    }
                    s.installWatcher(p, fd: fd, identity: identity, remote: true)
                }
            }
            return
        }
        let identity = FolderIdentity.of(p)
        let fd = open(p, O_EVTONLY)
        if fd < 0 { WatchBudget.shared.give(p, network: false); return }
        installWatcher(p, fd: fd, identity: identity, remote: false)
    }

    /// Share folders whose watch is being opened (off the main thread).
    private var watchOpening = Set<String>()

    /// Watchers of folders on shares run on their own queue: closing a share folder's handle is a request
    /// to the server (it waited for the server on the main thread each time you left a folder - 0.17.3).
    private static let networkWatchQueue = DispatchQueue(label: "find.watch.network", qos: .utility)

    private func installWatcher(_ p: String, fd: Int32, identity: FolderIdentity?, remote: Bool) {
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link],
                                                            queue: remote ? FileListController.networkWatchQueue : DispatchQueue.main)
        src.setEventHandler { [weak self] in
            let ev = src.data
            if remote {
                DispatchQueue.main.async { self?.watchEvent(p, ev: ev, identity: identity) }
            } else {
                self?.watchEvent(p, ev: ev, identity: identity)
            }
        }
        src.setCancelHandler {
            close(fd)
            WatchBudget.shared.give(p, network: remote)
        }
        watchers[p] = src
        src.resume()
    }

    private func watchEvent(_ p: String, ev: DispatchSource.FileSystemEvent, identity: FolderIdentity?) {
        do {
            let s = self
            if ev.contains(.delete) || ev.contains(.rename) {
                s.watchers[p]?.cancel()
                s.watchers[p] = nil
                s.verifyAfterEvent(p, identity: identity, event: ev.contains(.delete) ? "delete" : "rename")
                return
            }
            s.scheduleReload(p)
        }
    }

    private func verifyAfterEvent(_ p: String, identity: FolderIdentity?, event: String) {
        let myPath = path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let verdict = FolderWatchCheck.verify(p, watched: identity)
            let renamedTo = verdict == .gone ? FolderWatchCheck.renamed(p, watched: identity) : nil   // alpha.96
            DispatchQueue.main.async {
                guard let s = self else { return }
                Log.shared?.info("WATCH \(event) event for \(p): checked on disk, result \(verdict.name)")
                if s.path != myPath || s.resultsMode { return }
                if verdict == .gone {
                    if p == s.path, let to = renamedTo, let follow = s.onFolderRenamed {
                        Log.shared?.info("WATCH the folder shown was renamed; the pane follows it")
                        follow(p, to)
                    } else if p == s.path {
                        s.onFolderGone?(p)
                    } else {
                        s.scheduleReload(Paths.parent(p))
                    }
                } else {
                    let now = Date()
                    let recent = (s.falseAlarms[p] ?? []).filter { now.timeIntervalSince($0) < 10 } + [now]
                    s.falseAlarms[p] = recent
                    if recent.count >= 3 {
                        s.watchPaused.insert(p)
                        Log.shared?.warn("WATCH paused for \(p): \(recent.count) false delete/rename events in 10 s (typical of network shares). Use Refresh to update this folder.")
                    }
                    // Still there (or can't be reached right now): stay and refresh. The reload
                    // watches the folder again, and shows a notice if it can't be read.
                    s.scheduleReload(p)
                }
            }
        }
    }

    private var heldForBusy = Set<String>()

    private func scheduleReload(_ p: String) {
        if reloadScheduled.contains(p) { return }
        reloadScheduled.insert(p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let s = self else { return }
            s.reloadScheduled.remove(p)
            if s.resultsMode { return }
            // 0.17: not while a name is being typed in place (the new rows would cover the field).
            if s.holdReloads?() == true { s.scheduleReload(p); return }
            // alpha.32: a move or copy of ours is working in this folder: read it once it is done.
            if BusyFolders.isBusy(p, holding: s.heldForBusy.insert(p).inserted) { s.scheduleReload(p); return }
            s.heldForBusy.remove(p)
            if p == s.path {
                s.load(s.path, selectPaths: [], showHidden: Prefs.showHidden)
            } else if let node = s.node(forPath: p), node.children != nil {
                s.loadChildren(node)
            }
        }
    }

    func stopWatching() {
        StallWatch.mark("stopping folder watchers (\(watchers.count)) for \(path)")
        for (_, w) in watchers { w.cancel() }
        watchers.removeAll()
    }

    // MARK: Folder sizes (optional)

    private func applyCachedSizes(_ nodes: [FileNode]) {
        if folderSizeCache.isEmpty { return }
        for n in nodes where n.entry.kind == .directory {
            if let sz = folderSizeCache[n.path] { n.entry.size = sz }
        }
    }

    /// Forget calculated sizes (Refresh), so they are counted again.
    func clearFolderSizes() {
        folderSizeCache.removeAll()
        sizeGeneration.value += 1
        sizeQueue.cancelAllOperations()
    }

    private func queueFolderSizes(_ nodes: [FileNode]) {
        // alpha.78: by the kind of place shown - startup disk, mounted drive or network share (on a share,
        // counting every folder's contents means many requests to the server).
        guard Prefs.folderSizes(at: path), !resultsMode else { return }
        let gen = sizeGeneration.value
        let flag = sizeGeneration
        for n in nodes where n.entry.kind == .directory && n.entry.size < 0 {
            let p = n.path
            if folderSizeCache[p] != nil { continue }
            sizeQueue.addOperation { [weak self] in
                if flag.value != gen { return }
                let r = FolderSize.compute(p, isCancelled: { flag.value != gen })
                if r.cancelled { return }
                DispatchQueue.main.async {
                    guard let s = self, flag.value == gen else { return }
                    s.folderSizeCache[p] = r.bytes
                    if let node = s.node(forPath: p) {
                        node.entry.size = r.bytes
                        s.table.reloadItem(node)
                    }
                    if s.spec.column == .size { s.scheduleSizeResort() }
                }
            }
        }
    }

    private func scheduleSizeResort() {
        if sizeResortScheduled { return }
        sizeResortScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let s = self else { return }
            s.sizeResortScheduled = false
            s.resort()
        }
    }

    /// Called when the folder-size option is switched.
    func folderSizeOptionChanged() {
        if Prefs.folderSizes(at: path) {
            queueFolderSizes(roots)
        } else {
            clearFolderSizes()
            for i in 0..<table.numberOfRows {
                if let n = table.item(atRow: i) as? FileNode, n.entry.kind == .directory { n.entry.size = -1 }
            }
            table.reloadData()
        }
    }

    // MARK: Virtual folders (Archives)

    private func loadVirtual(_ newPath: String, selectPaths: [String], source: VirtualFolderSource) {
        let same = newPath == path
        let keep = selectPaths.isEmpty && same ? selectedPaths() : selectPaths
        token += 1
        let myToken = token
        stopWatching()
        TagWatcher.shared.watch(owner: self, folder: nil)
        path = newPath
        resultsMode = true
        virtualFolder = true
        virtualStatus = "Reading the index\u{2026}"
        applyVisibleColumns()
        loading = true
        if !same {
            retire(roots)
            roots = []
            expandedPaths.removeAll()
            result = FolderReadResult()
            table.reloadData()
            table.scrollToTop()
        }
        virtualPaging = nil
        FileListController.virtualRequestSort = serverSortProvider?() ?? sortForServer
        beforeVirtualRequest?()
        virtualServerSort = FileListController.virtualRequestSort
        source.list(newPath) { [weak self] entries, status in
            let handed = FileListController.virtualHandOver
            FileListController.virtualHandOver = nil
            guard let me = self, me.token == myToken else { return }
            me.virtualPaging = handed
            me.virtualStatus = status
            me.retire(me.roots)
            // alpha.134: Elvis's "N more items" note stays last, whatever the sort. alpha.138: Elvis's own
            // order (its sort= value), never sorted here.
            let sorted = ElvisCatalog.isElvis(newPath) ? entries : Listing.sorted(entries, by: me.currentSort, kindOf: KindCache.shared.kind)
            let more = sorted.filter { ElvisCatalog.isMoreEntry($0.path) }
            me.roots = (sorted.filter { !ElvisCatalog.isMoreEntry($0.path) } + more).map { FileNode($0, parent: nil) }
            me.loading = false
            me.table.reloadData()
            me.restoreExpansion(me.roots)          // alpha.26: folders opened in place stay open
            me.select(paths: keep, scroll: !keep.isEmpty)
            me.onRootsChanged?()
            me.onLoaded?()
        }
    }

    /// alpha.154 (user): an Elvis tab coming back - its folder as it was left (the items loaded then, what loads
    /// next, the status), nothing asked of Elvis.
    func showVirtualKept(_ newPath: String, entries: [FileEntry], status: String, paging: AnyObject?, serverSort: String, select sel: [String]) {
        token += 1
        stopWatching()
        TagWatcher.shared.watch(owner: self, folder: nil)
        if newPath != path { wantSelected = []; pendingSelect = [] }
        path = newPath
        resultsMode = true
        scoreResults = false
        virtualFolder = true
        virtualStatus = status
        virtualServerSort = serverSort
        applyVisibleColumns()
        retire(roots)
        roots = entries.map { FileNode($0, parent: nil) }
        expandedPaths.removeAll()
        result = FolderReadResult()
        loading = false
        table.reloadData()
        virtualPaging = paging
        select(paths: sel, scroll: false)
        onRootsChanged?()
        onLoaded?()
    }

    /// The top-level items shown (an Elvis tab keeps them when it is left).
    var topEntries: [FileEntry] { return roots.map { $0.entry } }

    /// Put the list's scroll position back (an Elvis tab coming back).
    func setScrollY(_ y: CGFloat) {
        let clip = scroll.contentView
        let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, y), maxY)))
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: Search results

    /// alpha.154: `at` - the place the results belong to (an Elvis tab put back from memory: its folder).
    func beginResults(at place: String? = nil) {
        if let p = place, p != path {
            wantSelected = []
            pendingSelect = []
            path = p
            TagWatcher.shared.watch(owner: self, folder: nil)
        }
        virtualPaging = nil
        token += 1
        stopWatching()
        resultsMode = true
        scoreResults = false
        virtualFolder = false
        loading = true
        retire(roots)
        roots = []
        result = FolderReadResult()
        applyVisibleColumns()
        table.reloadData()
    }

    func appendResults(_ entries: [FileEntry]) {
        guard resultsMode else { return }
        let keep = selectedPaths()
        let s = currentSort
        retire(roots)
        if keepsServerOrder {
            // alpha.138: Elvis's pages arrive in Elvis's order: added at the end ("N more items" stays last).
            let old = roots.filter { !ElvisCatalog.isMoreEntry($0.path) }
            let oldMore = roots.filter { ElvisCatalog.isMoreEntry($0.path) }
            roots = old + entries.filter { !ElvisCatalog.isMoreEntry($0.path) }.map { FileNode($0, parent: nil) }
                + (oldMore + entries.filter { ElvisCatalog.isMoreEntry($0.path) }.map { FileNode($0, parent: nil) }).suffix(1)
        } else if roots.count + entries.count <= 20_000 {
            let all = Listing.sorted(roots.map { $0.entry } + entries, by: s, kindOf: KindCache.shared.kind)
            // alpha.136: Elvis's "N more items" note stays last
            let more = all.filter { ElvisCatalog.isMoreEntry($0.path) }
            roots = (more.isEmpty ? all : all.filter { !ElvisCatalog.isMoreEntry($0.path) } + more).map { FileNode($0, parent: nil) }
        } else {
            roots.append(contentsOf: entries.map { FileNode($0, parent: nil) })
        }
        table.reloadData()
        select(paths: keep, scroll: false)
    }

    /// After a rename inside search results: show the new name in place.
    func updateResult(_ oldPath: String, to newPath: String) {
        guard resultsMode, let n = node(forPath: oldPath) else { return }
        var e: Int32 = 0
        if let fresh = FileEntry.make(path: newPath, err: &e) {
            n.entry = fresh
            table.reloadItem(n)
        }
    }

    /// P25: the whole ranked list again (best first), the selection kept.
    func replaceResults(_ entries: [FileEntry]) {
        guard resultsMode else { return }
        let keep = selectedPaths()
        retire(roots)
        roots = entries.map { FileNode($0, parent: nil) }
        table.reloadData()
        select(paths: keep, scroll: false)
        onRootsChanged?()
    }

    /// alpha.89: a Subfolders view whose folders changed: the items of each folder in `replace` replaced by
    /// its new ones, items under `gone` folders taken off, `added` (new subfolders' items) put in. The
    /// selection is kept.
    func updateFolderResults(replace: [String: [FileEntry]], gone: [String], added: [FileEntry]) {
        guard resultsMode, !virtualFolder else { return }
        let keep = selectedPaths()
        let drop: (FileEntry) -> Bool = { e in
            let dir = Paths.parent(e.path)
            return replace[dir] != nil || gone.contains(where: { dir == $0 || Paths.isInside(dir, root: $0) })
        }
        let all = roots.map { $0.entry }.filter { !drop($0) } + replace.values.flatMap { $0 } + added
        retire(roots)
        roots = (all.count <= 20_000 ? Listing.sorted(all, by: currentSort, kindOf: KindCache.shared.kind) : all).map { FileNode($0, parent: nil) }
        table.reloadData()
        select(paths: keep, scroll: false)
        onRootsChanged?()
    }

    func endResults() {
        loading = false
        if roots.count > 20_000 { resort() }
    }

    // MARK: Selection

    var allLoadedEntries: [FileEntry] {
        var out: [FileEntry] = []
        for i in 0..<table.numberOfRows {
            if let n = table.item(atRow: i) as? FileNode { out.append(n.entry) }
        }
        return out
    }

    var rootCount: Int { return roots.count }

    func selectedNodes() -> [FileNode] {
        return table.selectedRowIndexes.compactMap { table.item(atRow: $0) as? FileNode }
    }

    /// Every selected file - a set row counts as all its members (commands act on whole sets).
    func selectedEntries() -> [FileEntry] {
        return selectedNodes().flatMap { $0.entries }
    }

    /// One entry per selected row (a set: its representative) - preview, inspector.
    func selectedRowEntries() -> [FileEntry] {
        return selectedNodes().map { $0.entry }
    }

    /// The other files of the set whose row is `path` (empty if it isn't a set row).
    func setMembers(of path: String) -> [FileEntry] {
        return node(forPath: path)?.members ?? []
    }

    func selectedNames() -> [String] {
        return selectedEntries().map { $0.name }
    }

    /// alpha.100: the pane this list belongs to, for "Open in Contact Sheet" (docs/LAYOUT.md 3).
    var sheetSource: (() -> BrowserPane?)?

    /// Space: Fast Preview, or macOS Quick Look if chosen in Settings.
    func previewSelection() {
        // PhotoLab: Space on one folder shows it in the Contact Sheet window, in a new tab (alpha.97, user:
        // it no longer replaces the tab shown; a folder already open in a tab goes to that tab), Shift-Space
        // too. Shift-Space on a file: its folder in a new Contact Sheet tab, with the file selected.
        let rows = selectedRowEntries()
        let shift = NSEvent.modifierFlags.contains(.shift)
        // alpha.143 (user): nothing selected - as if Space was pressed on the folder shown
        if rows.isEmpty, !path.isEmpty, let d = NSApp.delegate as? AppDelegate {
            FastPreview.shared.close()
            d.openContactSheet(path, newTab: true, from: sheetSource?())
            return
        }
        if rows.count == 1, let f = rows.first, let d = NSApp.delegate as? AppDelegate {
            if f.kind == .directory && FileDrag.isDropFolder(f) {
                FastPreview.shared.close()
                d.openContactSheet(f.path, newTab: true, from: sheetSource?())
                return
            }
            if shift && f.kind == .file {
                FastPreview.shared.close()
                d.openContactSheet(Paths.parent(f.path), select: [f.name], newTab: true, from: sheetSource?())
                return
            }
        }
        if Prefs.spaceOpensQuickLook {
            FastPreview.shared.close()
            quickLook.toggle()
        } else {
            quickLook.close()
            FastPreview.shared.toggle(for: self)
        }
    }

    /// Row of the first selected item (for "3 of 120").
    func selectedRowIndex() -> Int? {
        let i = table.selectedRowIndexes.first
        return i
    }

    func selectedPaths() -> [String] {
        return selectedEntries().map { $0.path }
    }

    func node(forPath p: String) -> FileNode? {
        for i in 0..<table.numberOfRows {
            if let n = table.item(atRow: i) as? FileNode, n.path == p || n.members.contains(where: { $0.path == p }) { return n }
        }
        return nil
    }

    func select(names: [String], scroll: Bool) {
        select(paths: names.map { Paths.join(path, $0) }, scroll: scroll)
    }

    /// Remember wanted items that aren't shown yet (for a few seconds).
    private func rememberMissing(_ wanted: [String]) {
        let shown = Set(selectedPaths())
        let missing = wanted.filter { !shown.contains($0) }
        wantSelected = missing
        wantSelectedUntil = missing.isEmpty ? Date.distantPast : Date().addingTimeInterval(6)
    }

    /// alpha.95: `path` is a row of this list (or a member of a set row) - nothing read.
    func lists(path: String) -> Bool {
        for i in 0..<table.numberOfRows {
            if let n = table.item(atRow: i) as? FileNode, n.path == path || n.members.contains(where: { $0.path == path }) { return true }
        }
        return false
    }

    func select(paths: [String], scroll: Bool) {
        if paths.isEmpty {
            table.deselectAll(nil)
            return
        }
        let wanted = Set(paths)
        var idx = IndexSet()
        for i in 0..<table.numberOfRows {
            if let n = table.item(atRow: i) as? FileNode,
                wanted.contains(n.path) || n.members.contains(where: { wanted.contains($0.path) }) { idx.insert(i) }
        }
        table.selectRowIndexes(idx, byExtendingSelection: false)
        if scroll, let first = idx.first { table.scrollRowToVisible(first) }
    }

    /// Select every loaded item with the same extension as `ext` (Find addition to the context menu).
    func selectAll(withExtension ext: String) {
        var idx = IndexSet()
        for i in 0..<table.numberOfRows {
            if let n = table.item(atRow: i) as? FileNode, n.entry.kind != .directory, n.entry.ext == ext { idx.insert(i) }
        }
        table.selectRowIndexes(idx, byExtendingSelection: false)
    }

    @objc func doubleClicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0, let n = table.item(atRow: row) as? FileNode else { return }
        onOpen?(n.entry)
    }

    // MARK: Outline data source / delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        return shown(item as? FileNode).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        return shown(item as? FileNode)[index]
    }

    // MARK: PhotoLab filter (Cmd-F, from PhotoLab 2): names containing the text, at every level;
    // opened folders stay so their matching contents can show. A set row matches if any member does.

    /// The text typed in the filter bar ("" = everything).
    private(set) var filterText = ""
    /// alpha.143: where a drop on the empty area goes while results are shown (a Subfolders view: its folder).
    var resultsDropFolder: (() -> String?)?
    /// alpha.143 (user): "Dirs Only" - the list view shows folders (and collections) only.
    private(set) var foldersOnly = false

    func setFoldersOnly(_ on: Bool) {
        if on == foldersOnly { return }
        let keep = selectedPaths()
        foldersOnly = on
        filterCache.removeAll(); rootFilterCache = nil
        table.reloadData()
        select(paths: keep, scroll: true)
        onRootsChanged?()
    }
    private var filterCache: [ObjectIdentifier: (count: Int, list: [FileNode])] = [:]
    private var rootFilterCache: (count: Int, list: [FileNode])?

    func setFilter(_ text: String) {
        if text == filterText { return }
        let keep = selectedPaths()
        filterText = text
        filterCache.removeAll(); rootFilterCache = nil
        table.reloadData()
        select(paths: keep, scroll: true)
        onRootsChanged?()
    }

    private func matches(_ n: FileNode) -> Bool {
        if n.entry.name.localizedCaseInsensitiveContains(filterText) { return true }
        return n.members.contains { $0.name.localizedCaseInsensitiveContains(filterText) }
    }

    /// A level as shown (filtered). Cached per level; a changed level (other count) is filtered again.
    private func shown(_ n: FileNode?) -> [FileNode] {
        let all = n == nil ? roots : (n!.children ?? [])
        if filterText.isEmpty && !foldersOnly { return all }
        if let n = n {
            if let c = filterCache[ObjectIdentifier(n)], c.count == all.count { return c.list }
        } else if let c = rootFilterCache, c.count == all.count {
            return c.list
        }
        let list = all.filter {
            (!foldersOnly || isFolderRow($0)) && (filterText.isEmpty || matches($0) || ($0.children != nil && table.isItemExpanded($0)))
        }
        if let n = n { filterCache[ObjectIdentifier(n)] = (all.count, list) } else { rootFilterCache = (all.count, list) }
        return list
    }

    /// alpha.165 (user: Dirs Only showed nothing in search results): a folder row for Dirs Only. Not
    /// isExpandable - search results never open in place, so every result counted as "not a folder".
    private func isFolderRow(_ n: FileNode) -> Bool {
        if !n.entry.isFolderLike { return false }
        if n.entry.ext == "app" || KindCache.shared.isPackage(n.entry) { return false }
        return true
    }

    /// The top level as shown (the filter applied) - the thumbnail views and photo tools follow it.
    var shownRootEntries: [FileEntry] { return shown(nil).flatMap { $0.entries } }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? FileNode else { return false }
        return isExpandable(n)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        return ThemedRowView()
    }

    private func dateText(_ t: Double, width: CGFloat) -> String {
        if t <= 0 { return "--" }
        let d = Date(timeIntervalSince1970: t)
        // alpha.165 (user): year-month-day at every width.
        if width < 110 { return DisplayDate.day(d) }
        if width < 150 { return DisplayDate.minute(d) }
        return DisplayDate.second(d)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let col = tableColumn, let n = item as? FileNode else { return nil }
        let e = n.entry
        let id = col.identifier
        let isName = id.rawValue == "name"
        let v = (outlineView.makeView(withIdentifier: id, owner: nil) as? ThemedCellView) ?? ThemedCellView.make(identifier: id, withIcon: isName)
        v.secondary = !isName
        v.toolTip = nil
        switch id.rawValue {
        case "name":
            var text = e.name
            if n.loading { text += "  \u{2026}" }
            if let fe = n.error { text += "  (can't open: \(fe.reason))" }
            // PhotoLab: a metadata change still being written.
            if n.entries.contains(where: { MetaPending.shared.contains($0.path) }) { text += "  \u{27F3} writing\u{2026}" }
            // alpha.134 Elvis: archived (on tape), checked out.
            if ElvisCatalog.isElvis(e.path) { for b in ElvisCatalog.shared.badges(e.path) { text += "   " + b } }
            v.textField?.stringValue = text
            v.imageView?.image = IconCache.shared.icon(for: e)
            v.imageView?.alphaValue = e.isHidden ? 0.5 : 1.0
            v.labelColors = TagCache.shared.colors(e.path)
        case "match":
            let d = e.matchDistance
            if scoreResults {
                v.textField?.stringValue = d < 0 ? "" : String(format: "%.0f%%", max(0, 1 - Double(d) / 10000) * 100)
            } else {
                v.textField?.stringValue = d < 0 ? "" : (d == 0 ? "exact" : "\(d) typo\(d == 1 ? "" : "s")")
            }
        case "folder":
            let parent = FileListController.virtualSource?.displayPath(Paths.parent(e.path)) ?? Paths.parent(e.path)
            v.textField?.stringValue = parent
            v.toolTip = parent
        case "modified":
            v.textField?.stringValue = dateText(e.modified, width: col.width)
        case "created":
            v.textField?.stringValue = dateText(e.created, width: col.width)
        case "added":
            v.textField?.stringValue = dateText(e.added, width: col.width)
        case "size":
            if e.kind == .directory && e.size < 0 && Prefs.folderSizes(at: path) && !resultsMode {
                v.textField?.stringValue = "\u{2026}"
            } else {
                v.textField?.stringValue = Listing.sizeText(e.size)
            }
        case "kind":
            v.textField?.stringValue = KindCache.shared.kind(e)
        case "ext":
            v.textField?.stringValue = e.kind == .file ? FileSets.extLabel(e.name, members: n.members) : ""
        default:
            v.textField?.stringValue = ""
        }
        v.applyTheme()
        if isName && (e.isHidden || n.error != nil) {
            v.textField?.textColor = n.error != nil ? ThemeManager.shared.warning : ThemeManager.shared.secondaryText
        }
        return v
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = outlineView.sortDescriptors.first, let key = d.key, let col = SortColumn(rawValue: key) else { return }
        spec.column = col
        spec.ascending = d.ascending
        Prefs.sortSpec = spec
        if Prefs.rememberSort && !path.isEmpty && !applyingFolderSort { Prefs.setFolderSort(path, thumbnails: false, col.rawValue, d.ascending) }
        // alpha.136: an Elvis folder is asked again in the new order (alpha.138: always - Elvis orders, PhotoLab
        // never sorts an Elvis list itself); Elvis search results ask their pane to search again.
        if ElvisCatalog.isElvis(path) && virtualFolder {
            reload(showHidden: Prefs.showHidden)
            return
        }
        if keepsServerOrder {
            onServerSortChanged?()
            return
        }
        resort()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // The Fast Preview follows at once (it is cheap and prepares neighbours ahead). Everything else
        // (status bar, inspector, grid, Quick Look) waits until the selection pauses for a moment, so
        // holding an arrow key with a fast key repeat moves the list smoothly on every repeat.
        FastPreview.shared.selectionChanged(from: self)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(selectionSettled), object: nil)
        perform(#selector(selectionSettled), with: nil, afterDelay: 0.05)
    }

    @objc private func selectionSettled() {
        quickLook.selectionChanged()
        onSelectionChanged?()
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        // alpha.165: only a column the user drags is remembered (AppKit also posts this for its own fitting).
        if !fitting, let header = table.headerView, header.resizedColumn >= 0,
           header.resizedColumn < table.tableColumns.count {
            let c = table.tableColumns[header.resizedColumn]
            if c.identifier.rawValue != "name" {
                var w = Prefs.columnWidths
                w[c.identifier.rawValue] = Double(c.width)
                Prefs.columnWidths = w
                // every other list takes the new width (once the drag pauses)
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(announceWidths), object: nil)
                perform(#selector(announceWidths), with: nil, afterDelay: 0.3)
            }
        }
        // Dates switch between short and long forms with the column width.
        if let col = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
            ["modified", "created", "added"].contains(col.identifier.rawValue) {
            let ci = table.column(withIdentifier: col.identifier)
            let rows = table.rows(in: table.visibleRect)
            if ci >= 0 && rows.length > 0 {
                table.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)),
                                 columnIndexes: IndexSet(integer: ci))
            }
        }
    }

    /// PhotoLab (from PhotoLab 1/2): pressing the same letter again goes to the next name starting with
    /// it ("ccc" = third "c..."), and a name that matches nothing goes to the nearest one (the last
    /// name sorting before it), instead of doing nothing.
    func outlineView(_ outlineView: NSOutlineView, nextTypeSelectMatchFromItem startItem: Any, toItem endItem: Any, for searchString: String) -> Any? {
        let count = outlineView.numberOfRows
        guard count > 0, !searchString.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        func name(_ r: Int) -> String? { return (outlineView.item(atRow: r) as? FileNode)?.entry.name }
        func starts(_ r: Int, _ s: String) -> Bool {
            return name(r)?.range(of: s, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }
        let chars = Array(searchString)
        if chars.count > 1, Set(chars).count == 1 {
            let letter = String(chars[0])
            let from = outlineView.selectedRow
            for i in 1...count {
                let r = ((from < 0 ? -1 : from) + i) % count
                if starts(r, letter) { return outlineView.item(atRow: r) }
            }
            return nil
        }
        var r = outlineView.row(forItem: startItem)
        let end = outlineView.row(forItem: endItem)
        if r < 0 { r = 0 }
        for _ in 0..<count {
            if starts(r, searchString) { return outlineView.item(atRow: r) }
            r = (r + 1) % count
            if r == end { break }
        }
        var best: (row: Int, name: String)?
        var first: (row: Int, name: String)?
        for i in 0..<count {
            guard let nm = name(i) else { continue }
            if nm.localizedStandardCompare(searchString) == .orderedAscending {
                if best == nil || nm.localizedStandardCompare(best!.name) == .orderedDescending { best = (i, nm) }
            } else if first == nil || nm.localizedStandardCompare(first!.name) == .orderedAscending {
                first = (i, nm)
            }
        }
        if let b = best ?? first { return outlineView.item(atRow: b.row) }
        return nil
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        if let c = tableColumn, c.identifier.rawValue != "name" { return nil }
        return (item as? FileNode)?.entry.name
    }

    /// alpha.90: what other apps are offered follows Settings > Lockdown, and the Dock's Trash may take
    /// the drag (it answers "delete": the source does the work - here, Move to Trash).
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        table.setDraggingSourceOperationMask(Lockdown.dragMask(trash: true), forLocal: false)
    }

    /// Dragging files (to folders in Find, to other panes, the sidebar, or other apps).
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation == .delete {
            let dragged = FileDrag.pathsOnPasteboard(session.draggingPasteboard)
            App.log.info("DRAG \(dragged.count) item(s) to the Trash")
            if !dragged.isEmpty { onDraggedToTrash?(dragged) }
            return
        }
        if operation.contains(.move) || operation.contains(.delete) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.onMovedAway?() }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? FileNode else { return nil }
        // 1.0.0-alpha.22: Archives (alpha.134: and Elvis) entries are not files. alpha.141: an Elvis asset drags as
        // itself - dropped on a folder it is downloaded, after asking (ElvisTransfer).
        if VirtualPlaces.isVirtual(n.path) { return ElvisDrag.writer(n.path) }
        return NSURL(fileURLWithPath: n.path)
    }

    // MARK: Dropping files

    /// Where a drop at this spot goes: onto a folder row = into it; between the items of an open folder =
    /// into that folder; anywhere else = into the folder this list shows.
    private func dropDestination(item: Any?, childIndex: Int) -> (dest: String, onItem: FileNode?)? {
        if let n = item as? FileNode {
            guard FileDrag.isDropFolder(n.entry) else {
                // On a file: into the folder that file is in (its parent row, or the list's folder).
                if let p = n.parent { return (p.path, p) }
                if resultsMode { return resultsDropFolder?().map { ($0, nil) } }
                return (path, nil)
            }
            return (n.path, n)
        }
        if path.isEmpty { return nil }
        if resultsMode { return resultsDropFolder?().map { ($0, nil) } }     // alpha.143: a Subfolders view: its folder
        return (path, nil)
    }

    /// alpha.42 (user), as in Finder: on a folder's row only its icon and name take a drop into it; the
    /// rest of the row (after the name, other columns) is the folder that row is in - so items of an
    /// open folder can be dragged out into its parent by dropping next to the folder.
    private func refined(_ t: (dest: String, onItem: FileNode?), item: Any?, info: NSDraggingInfo) -> (dest: String, onItem: FileNode?)? {
        guard let n = item as? FileNode, t.onItem === n, FileDrag.isDropFolder(n.entry) else { return t }
        let p = table.convert(FileDrag.location(info), from: nil)
        let row = table.row(forItem: n)
        let col = table.column(at: p)
        guard row >= 0, col >= 0 else { return t }
        var onName = false
        if table.tableColumns[col].identifier.rawValue == "name",
            let cell = table.view(atColumn: col, row: row, makeIfNecessary: false) as? NSTableCellView {
            let q = cell.convert(p, from: table)
            var end = cell.bounds.maxX
            if let tf = cell.textField {
                let w = tf.attributedStringValue.size().width
                end = min(tf.frame.maxX, tf.frame.minX + w) + 6
            }
            onName = q.x <= end
        }
        if onName { return t }
        if let parent = n.parent { return (parent.path, parent) }
        return resultsMode ? nil : (path, nil)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        // alpha.71: a new drag over this list - remember which folders are open now (they stay open).
        if Date().timeIntervalSince(lastDropHover) > 1.5 { dragStartOpen = openFolderPaths() }
        lastDropHover = Date()
        if CommDrag.item(info) != nil {           // alpha.84: Comm path - the whole list, to go there
            guard onGoTo != nil else { return [] }
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .generic
        }
        guard let first = dropDestination(item: item, childIndex: index),
            let target = refined(first, item: item, info: info) else { return [] }
        let op = FileDrag.operation(info, sources: FileDrag.paths(info), dest: target.dest)
        if op.isEmpty { return [] }
        // Highlight the whole folder row, or the whole list for the list's own folder.
        outlineView.setDropItem(target.onItem, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return op
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if let c = CommDrag.item(info) {
            guard let go = onGoTo else { return false }
            DispatchQueue.main.async { go(c.path, c.isDir) }
            return true
        }
        // The item is the one validateDrop set (already refined).
        guard let target = dropDestination(item: item, childIndex: index) else { return false }
        let sources = FileDrag.paths(info)
        let op = FileDrag.operation(info, sources: sources, dest: target.dest)
        if op.isEmpty { return false }
        onDrop?(sources, target.dest, op == .move)
        DispatchQueue.main.async { [weak self] in self?.closeDragOpened() }   // alpha.28
        return true
    }
}

/// An Int that can be read from a background thread while the main thread changes it.
final class AtomicInt {
    private let lock = NSLock()
    private var v = 0
    var value: Int {
        get {
            lock.lock()
            defer { lock.unlock() }
            return v
        }
        set {
            lock.lock()
            v = newValue
            lock.unlock()
        }
    }
}

/// alpha.81: what a tab keeps of its listing when it is left (FileListController.keptListing).
struct KeptListing {
    let path: String
    let result: FolderReadResult
    let stamp: StatInfo?
}

/// How a kept listing is checked when its tab comes back.
enum KeptCheck: CustomStringConvertible {
    case none, full
    var description: String { switch self { case .none: return "none (unchanged)"; case .full: return "full read" } }
}

/// alpha.80: the empty contact sheet of a combo window (BrowserPane.emptySheet): lists nothing.
final class EmptySheetSource: VirtualFolderSource {
    static let shared = EmptySheetSource()
    func handles(_ path: String) -> Bool { return path == BrowserPane.emptySheet }
    func list(_ path: String, completion: @escaping ([FileEntry], String) -> Void) { completion([], "") }
    func displayPath(_ path: String) -> String { return "" }
}

/// 1.0.0-alpha.22: a place whose folders are not on disk (Archives). `list` answers on the main thread.
protocol VirtualFolderSource: AnyObject {
    func handles(_ path: String) -> Bool
    func list(_ path: String, completion: @escaping ([FileEntry], String) -> Void)
    /// Readable form of a virtual path (the path itself for other paths).
    func displayPath(_ path: String) -> String
}
