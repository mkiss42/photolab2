// BrowserPane.swift
// One browser pane: tabs, navigation, path bar, search, view buttons, file list / grid, status bar.
// A Find window (BrowserWindowController) holds one or more panes side by side, plus the sidebar
// and the inspector, which serve whichever pane has the focus. As a view controller the pane sits in
// the responder chain behind its views, so menu commands reach the pane that has the keyboard.

import AppKit

final class BrowserTab {
    var path: String
    var back: [String] = []
    var forward: [String] = []
    var selection: [String] = []
    /// alpha.80: a contact sheet tab shows its folder with all subfolders (kept per tab).
    var recursive = false
    /// alpha.81: what the tab showed when it was left (Contact Sheet), shown again without reading.
    var kept: KeptListing?
    /// ... and, for a Subfolders tab, the pictures of the whole tree with its status line and its folders.
    var keptRecursive: (entries: [FileEntry], status: String, folders: [String])?
    /// ... and the stars and details known then.
    var facts: [String: PhotoFacts]?
    var factsSig = ""
    /// alpha.82: while the tab is not shown, its folder is watched (kqueue; on a share the server pushes change
    /// notices - SMB2 CHANGE_NOTIFY - nothing is polled). alpha.88: a Subfolders tab watches every folder of
    /// its tree. `changed`: a notice came (or a folder could not be watched): the tab is read again when it
    /// comes back; otherwise nothing is read.
    var watchSet: FolderWatchSet?
    var changed = false
    var watchToken = 0
    /// alpha.118: the FTP server this tab shows (nil: its local folder). Each tab has its own; the pane shows
    /// the front tab's. `path` stays the tab's local folder (Back at the FTP top goes there).
    var ftp: FTPBrowser?
    /// alpha.125 (user): how far down the tab was scrolled when it was left, in which view and folder; put
    /// back when the tab comes to the front (two tabs on one folder keep their own places).
    var scroll: (path: String, mode: String, y: CGFloat)?
    /// alpha.154 (user): an Elvis tab's view as it was left (the items loaded, what loads next, selection,
    /// scroll), put back as it was when the tab comes to the front - Elvis is not asked again.
    var keptElvis: KeptElvis?

    func stopWatch() { watchToken += 1; watchSet?.cancelAll(); watchSet = nil }
    func forgetKept() { kept = nil; keptRecursive = nil; facts = nil; changed = false; stopWatch() }

    init(path: String) {
        self.path = path
    }
}

final class BrowserPane: NSViewController, FileTableActions, PathBarDelegate, TabBarDelegate, NSSearchFieldDelegate {

    /// The window this pane lives in.
    weak var host: BrowserWindowController?
    /// alpha.101: this pane's number in its window's pane tree (PaneLayout).
    var layoutID = 0
    private let fallbackUndo = UndoManager()
    /// One undo history per window, shared by its panes.
    var undoStack: UndoManager { return host?.undoStack ?? fallbackUndo }
    var window: NSWindow? { return view.window }   // the view is made in init (viewIfLoaded is 10.14+)
    private(set) var tabs: [BrowserTab] = []
    private(set) var active = 0
    let list = FileListController()
    let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
    let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
    let search = SearchBarController()
    let grid = ThumbnailGrid(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let gridScroll = NSScrollView()
    /// Blue frame over the thumbnails in Photography Mode (drawn on top; clicks pass through).
    let photoOutline = OutlineOverlay()
    let photoBar = PhotoBar(frame: NSRect(x: 0, y: 0, width: 600, height: 32))
    var photoBarHeight: NSLayoutConstraint!
    var viewMode = Prefs.newPaneViewMode   // alpha.122 (user): Settings > General > New windows open in
    /// 0.17.1: closed (teardown done) - late callbacks do nothing.
    var isClosed = false
    var photoFilter = PhotoFilter()
    var photoFacts: [String: PhotoFacts] = [:]
    var photoFactsFolder = ""
    /// After a rating/metadata change: read the facts again without blanking the stars meanwhile.
    var keepFactsOnReload = false
    /// alpha.51: the hidden-files setting the folder was last read with (other settings need no read).
    var lastShowHidden = Prefs.showHidden
    /// alpha.35: a re-sort by a detail is due (details coming in).
    var sortRefreshPending = false
    var sortObserver: NSObjectProtocol?
    /// The metadata editor window open for this pane, if any.
    var metadataEditor: MetadataEditorWindow?
    /// 0.18: the open Find and Replace window of this pane.
    var findReplace: FindReplaceWindow?
    var factsProgress = (done: 0, total: 0)
    var syncingSelection = false
    var inlineEditor: InlineEditor?
    /// A new folder to start renaming in place once the list shows it.
    var pendingInlineRename: String?
    /// Scroll position per folder (list and grid), restored when coming back to it.
    var scrollMemory: [String: CGFloat] = [:]
    var pendingScroll: (path: String, y: CGFloat)?
    var gridShownPath = ""
    /// Opens another pane (the split-box button) and closes this one (the circled x).
    let splitButton = NSButton(image: ViewIcons.split, target: nil, action: nil)
    /// alpha.109 (user): New Folder in the folder shown, left of the view buttons (not one of them).
    let newFolderButton = NSButton(image: ViewIcons.newFolder, target: nil, action: nil)
    /// Opens another pane stacked (box with a horizontal divider).
    let stackButton = NSButton(image: ViewIcons.stack, target: nil, action: nil)
    private var splitButtonWidth: NSLayoutConstraint?
    private var stackButtonWidth: NSLayoutConstraint?
    /// Move this pane one place earlier / later (bottom right of the pane).
    private var moveEarlier: ThemedButton!
    private var moveLater: ThemedButton!
    let closeButton = NSButton(title: "", target: nil, action: nil)
    private(set) var isFocused = false
    let viewButtons = NSSegmentedControl(images: [ViewIcons.list, ViewIcons.sheet],   // alpha.106: List, Contact Sheet
                                         trackingMode: .selectOne, target: nil, action: nil)
    var searchEngine: SearchEngine?
    var lastSummary: SearchSummary?
    /// 0.16 Include subfolders: on/off, the folder whose tree is shown, and the current walk.
    var subfoldersOn = false
    /// The FTP server the front tab shows (nil: a local folder). alpha.118: kept per tab (BrowserTab.ftp) - before,
    /// it was the pane's, so its view covered every tab of the pane.
    var ftpBrowser: FTPBrowser? {
        get { return active < tabs.count ? tabs[active].ftp : nil }
        set { if active < tabs.count { tabs[active].ftp = newValue } }
    }
    /// alpha.118: the FTP browser whose view is in the pane now (taken down when another tab comes to the front).
    var shownFTP: FTPBrowser?
    /// alpha.118: some tab of this pane shows an FTP server (the pane can't be moved or docked then).
    var hasFTPTab: Bool { return tabs.contains { $0.ftp != nil } }
    var recursiveRoot: String?
    var recursiveToken = 0
    var searchStatus = ""
    var pendingSearchFolders: [String] = []
    var lastFolderSizeOption = Prefs.folderSizeSignature
    let mainPane = FillView()
    /// alpha.139 (user): an Elvis pane's look - the wordmark behind the button row and a blue line on top.
    private let elvisMark = ElvisWatermark()
    private let elvisLine = ElvisLine()
    /// alpha.143 (user): an Elvis pane's own tools, right of its list / Contact Sheet (0 wide elsewhere).
    private let elvisSideHost = NSView()
    private var elvisSideWidth: NSLayoutConstraint!
    private(set) var elvisSide: ElvisPaneTools?
    /// alpha.143 (user): the list view's "Dirs Only". alpha.165 (user): per pane - saved with its window, a new
    /// pane starts off (it used to start with the last click anywhere).
    private let dirsOnlyBox = NSButton(checkboxWithTitle: "Dirs Only", target: nil, action: nil)
    private(set) var dirsOnly = false

    @objc private func dirsOnlyClicked(_ sender: Any?) {
        dirsOnly = dirsOnlyBox.state == .on
        applyDirsOnly()
        App.log.info("Dirs Only " + (dirsOnly ? "on" : "off"))
    }

    /// alpha.165 (user): a reopened pane gets its own Dirs Only back (it used to take the last click
    /// anywhere, so one window's Dirs Only came back in every window).
    func restoreDirsOnly(_ on: Bool) {
        dirsOnly = on
        dirsOnlyBox.state = on ? .on : .off
        applyDirsOnly()
    }

    /// Only in the list view: the Contact Sheet always shows what is there.
    func applyDirsOnly() {
        let listView = viewMode != "photo" && ftpBrowser == nil
        dirsOnlyBox.isHidden = !listView
        list.setFoldersOnly(dirsOnly && listView)
    }
    /// 0.17.4: Glass behind the list / thumbnails (its own setting), under the list area.
    private let contentGlassHost = FillView()
    private var contentGlass: GlassBacking?
    private let navRow = FillView()
    private let statusBar = FillView()
    /// alpha.90 (user): the Contact Sheet's "Include:" menu, bottom right of the pane
    let includeLabel = NSTextField(labelWithString: "Include:")
    let includePopup = NSPopUpButton(frame: .zero, pullsDown: true)
    var includeStack: NSStackView!
    var include = SheetInclude(stored: UserDefaults.standard.dictionary(forKey: "contactSheetInclude"))   // alpha.109: as last closed
    /// alpha.122 (user): the Include menu stays open while ticks are changed (IncludeMenuState, BrowserPhoto).
    let includeMenuState = IncludeMenuState()
    /// 0.16: dim veil / focus glow over the whole pane (several panes only).
    let paneOverlay = PaneOverlay()
    private let statusLabel = makeLabel("")
    /// 0.17: turns while a remembered listing (FTP or network share) is checked in the background.
    let backgroundSpinner = NSProgressIndicator()
    /// PhotoLab (from PhotoLab 2): a spinner in the middle while a folder is read (nothing to show yet),
    /// and one in the status bar while thumbnails are being made.
    let loadingSpinner = NSProgressIndicator()
    let thumbSpinner = NSProgressIndicator()
    /// PhotoLab (PhotoLab 1's contact sheet): a very thin bar along the top of the thumbnails while
    /// the pictures' details (stars, colours, camera) are being read.
    let factsBar = ThinProgressBar()
    /// PhotoLab P15: the activity light (status bar, left).
    let activityLight = ActivityLight(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    var backgroundWrites = 0
    private var backgroundChecks = 0
    private let problemButton = makeButton("", nil, #selector(BrowserPane.showProblems(_:)))
    let overlay = makeLabel("")
    /// Shown under the message when a network share is disconnected.
    let reconnectButton: NSButton = {
        let b = NSButton(title: "Reconnect", target: nil, action: #selector(BrowserPane.reconnectShare(_:)))
        b.bezelStyle = .rounded
        b.toolTip = "Connect to the server again, at the same address"
        return b
    }()
    /// The network share (volume root) this pane lost, while the pane is still showing its place.
    var disconnectedRoot: String?
    /// "Connecting to ..." panel while a share is being connected, and which attempt it belongs to.
    var connectingPanel: ConnectingPanel?
    var connectTicket = 0
    private var backButton: ThemedButton!
    private var forwardButton: ThemedButton!
    private var upButton: ThemedButton!
    /// 1.0.0-alpha.22: "Manage Indexes..." (Archives only).
    var archiveButton: ThemedButton!
    private var tabBarHeight: NSLayoutConstraint!
    private var navRowHeight: NSLayoutConstraint!
    // PhotoLab: filter bar and path bar position.
    let filterBar = FillView()
    let filterField = NSSearchField()
    private var filterBarHeight: NSLayoutConstraint!
    private let pathRow = FillView()
    private var pathRowHeight: NSLayoutConstraint!
    private var pathBarTop: [NSLayoutConstraint] = []
    private var pathBarBottom: [NSLayoutConstraint] = []
    /// PhotoLab contact sheet: where it is, read-only (selectable, so it can be copied), at the top or
    /// the bottom as Settings put the path bar.
    /// alpha.100: the search field's width; none in a docked Contact Sheet (it has no search).
    private var searchMinWidth: NSLayoutConstraint!
    private var navStack: NSStackView!
    private var freeSpaceText = ""
    private var observers: [NSObjectProtocol] = []


    var currentPath: String { return tabs.isEmpty ? NSHomeDirectory() : tabs[active].path }

    /// PhotoLab: this pane shows a Contact Sheet. alpha.106 (user, docs/LAYOUT.md 2): the thumbnail view and
    /// the Contact Sheet are one view again, called Contact Sheet (viewMode "photo"): folders, navigation and
    /// search as before, tabs always shown, Subfolders per tab; it takes "Open in Contact Sheet" (AppDelegate).
    var isContactSheet: Bool { return viewMode == "photo" && ftpBrowser == nil }
    /// alpha.80 (P13): this pane is a combo window's contact sheet.
    var isCombo: Bool { return host?.isCombo ?? false }
    /// alpha.80: what an empty combo contact sheet shows - a virtual place with nothing in it (no reads,
    /// no watching; FileListController).
    static let emptySheet = "/.photolab-empty-sheet"
    var isEmptySheet: Bool { return currentPath == BrowserPane.emptySheet }

    init(path: String, host: BrowserWindowController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
        view = mainPane
        mainPane.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        buildUI()
        tabs = [BrowserTab(path: path)]
        active = 0
        observe()
        applyTheme()
        if host.isFloatingSheet || host.isCombo { restoreViewMode("photo") }   // they open as Contact Sheets
        applyPathBarPosition()
        showTab(0, select: [])
    }

    // MARK: PhotoLab path bar position (Settings > General: top or bottom, from PhotoLab 2)

    static var pathBarAtBottom: Bool {
        get { return UserDefaults.standard.bool(forKey: "pathBarAtBottom") }
        set { UserDefaults.standard.set(newValue, forKey: "pathBarAtBottom") }
    }

    /// alpha.122 (user): Settings > General can turn off side-by-side or stacked splits; their buttons go.
    func applySplitButtons() {
        let right = Prefs.allowSideBySide, down = Prefs.allowStacked
        splitButton.isHidden = !right
        stackButton.isHidden = !down
        splitButtonWidth?.constant = right ? 22 : 0
        stackButtonWidth?.constant = down ? 22 : 0
    }

    func applyPathBarPosition() {
        let bottom = BrowserPane.pathBarAtBottom
        NSLayoutConstraint.deactivate(bottom ? pathBarTop : pathBarBottom)
        if bottom { pathRow.addSubview(pathBar) } else { navRow.addSubview(pathBar) }
        NSLayoutConstraint.activate(bottom ? pathBarBottom : pathBarTop)
        navRow.isHidden = false
        navRowHeight.constant = bottom ? 34 : 62
        pathRowHeight.constant = bottom ? 32 : 0
        pathRow.isHidden = !bottom
    }

    // MARK: PhotoLab filter bar (Cmd-F)

    @objc func showFilter(_ sender: Any?) {
        if ftpBrowser != nil { NSSound.beep(); return }
        if ElvisCatalog.isElvis(currentPath) { focusSearch(sender); return }     // alpha.136: Cmd-F searches Elvis
        filterBarHeight.constant = 32
        filterBar.isHidden = false
        window?.makeFirstResponder(filterField)
    }

    @objc private func filterChanged(_ sender: Any?) {
        list.setFilter(filterField.stringValue.trimmingCharacters(in: .whitespaces))
        updateStatus()
    }

    func closeFilter(focusList: Bool) {
        filterField.stringValue = ""
        filterBarHeight.constant = 0
        filterBar.isHidden = true
        if !list.filterText.isEmpty { list.setFilter(""); updateStatus() }
        if focusList { window?.makeFirstResponder(focusView) }
    }

    /// Esc clears and hides the filter; Down arrow / Return go to the list or thumbnails.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === filterField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { closeFilter(focusList: true); return true }
        if commandSelector == #selector(NSResponder.moveDown(_:)) || commandSelector == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(focusView)
            if viewMode == "list" && list.table.selectedRow < 0 && list.table.numberOfRows > 0 {
                list.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
            return true
        }
        return false
    }

    /// PhotoLab contact sheet: show `folder` (in this tab, or a new one) with `select` selected.
    func showContactSheet(_ folder: String, select: [String], newTab: Bool, recursive: Bool = false) {
        // alpha.83 (user): a folder already open in a tab (the same way, with or without Subfolders): that tab.
        if newTab, let i = tabs.firstIndex(where: { $0.path == folder && $0.recursive == recursive }) {
            if i != active { saveTabState(); showTab(i, select: select) }
            else if !select.isEmpty { list.select(paths: select.map { Paths.join(folder, $0) }, scroll: true); grid.setSelection(paths: select.map { Paths.join(folder, $0) }) }
            return
        }
        // alpha.107 (user): an empty Contact Sheet tab in front takes the folder itself ("show this").
        if newTab && isEmptySheet && !isFTP && active < tabs.count {
            tabs[active].forgetKept()
            let t = BrowserTab(path: folder)
            t.recursive = recursive
            tabs[active] = t
            showTab(active, select: select)
            return
        }
        if newTab {
            saveTabState()
            let t = BrowserTab(path: folder)
            t.recursive = recursive
            tabs.insert(t, at: active + 1)
            showTab(active + 1, select: select)
        } else if folder == currentPath {
            tabs[active].recursive = recursive
            setContactSheetRecursive(recursive, folderShown: true)
            if !select.isEmpty { list.select(paths: select.map { Paths.join(folder, $0) }, scroll: true); grid.setSelection(paths: select.map { Paths.join(folder, $0) }) }
        } else {
            navigate(to: folder, select: select)                  // (navigating turns Subfolders off)
            tabs[active].recursive = recursive
            setContactSheetRecursive(recursive, folderShown: false)
        }
    }

    /// alpha.80 (P13): a folder from the combo window's tree or favourites: a new tab - or the empty tab,
    /// when nothing is open.
    func comboOpen(_ folder: String, recursive: Bool, select: [String] = []) {
        showContactSheet(folder, select: select, newTab: true, recursive: recursive)   // fills an empty tab (alpha.107)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Layout

    private func buildUI() {
        navRow.isBar = true
        statusBar.isBar = true
        backButton = makeButton("\u{2190}", self, #selector(goBack(_:)), tip: "Back (Cmd-[)")
        forwardButton = makeButton("\u{2192}", self, #selector(goForward(_:)), tip: "Forward (Cmd-])")
        upButton = makeButton("\u{2191}", self, #selector(goUp(_:)), tip: "Enclosing Folder (Cmd-Up)")
        // 1.0.0-alpha.22 Archives: shown only while the pane is in Archives.
        archiveButton = makeButton("Manage Indexes", self, #selector(manageArchiveIndexes(_:)),
                                   tip: "Add or remove the Find Anything indexes shown in Archives")
        archiveButton.isHidden = true
        navStack = NSStackView(views: [backButton, forwardButton, upButton, archiveButton])
        navStack.orientation = .horizontal
        navStack.spacing = 10
        navRow.addSubview(elvisMark)        // alpha.139: first, so it stays behind every button
        navRow.addSubview(navStack)
        navRow.addSubview(pathBar)
        navRow.addSubview(search.field)
        navRow.addSubview(viewButtons)
        navRow.addSubview(splitButton)
        navRow.addSubview(stackButton)
        navRow.addSubview(newFolderButton)
        newFolderButton.target = self
        newFolderButton.action = #selector(newFolderHere(_:))
        newFolderButton.isBordered = false
        newFolderButton.imageScaling = .scaleNone
        newFolderButton.toolTip = "New Folder in this folder (Shift-Cmd-N)"
        newFolderButton.translatesAutoresizingMaskIntoConstraints = false
        stackButton.target = self
        stackButton.action = #selector(openNewPaneStacked(_:))
        stackButton.isBordered = false
        stackButton.imageScaling = .scaleNone
        stackButton.toolTip = "Split Down: another pane under this one"
        stackButton.translatesAutoresizingMaskIntoConstraints = false
        navRow.addSubview(closeButton)
        splitButton.target = self
        splitButton.action = #selector(openNewPane(_:))
        splitButton.isBordered = false
        splitButton.imageScaling = .scaleNone
        splitButton.toolTip = "Split Right: another pane to the right of this one (Option-click a sidebar item to open it in a new pane)"
        splitButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.target = self
        closeButton.action = #selector(closePaneCommand(_:))
        closeButton.isBordered = false
        closeButton.toolTip = "Close this pane"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        viewButtons.target = self
        viewButtons.action = #selector(viewButtonClicked(_:))
        viewButtons.controlSize = .small
        viewButtons.segmentStyle = .texturedRounded
        viewButtons.setToolTip("as List (Cmd-1)", forSegment: 0)
        viewButtons.setToolTip("as Contact Sheet (Cmd-2)", forSegment: 1)
        viewButtons.translatesAutoresizingMaskIntoConstraints = false
        pathBar.delegate = self
        navStack.translatesAutoresizingMaskIntoConstraints = false
        pathBar.translatesAutoresizingMaskIntoConstraints = false
        search.field.translatesAutoresizingMaskIntoConstraints = false
        // 0.17: two rows - the path bar alone on top (full width), everything else on the row below:
        // Back / Forward / Up on the left; views, new-pane buttons, search and close on the right.
        let row2 = navRow.bottomAnchor
        pathBarTop = [
            pathBar.leadingAnchor.constraint(equalTo: navRow.leadingAnchor, constant: 8),
            pathBar.trailingAnchor.constraint(equalTo: navRow.trailingAnchor, constant: -8),
            pathBar.topAnchor.constraint(equalTo: navRow.topAnchor, constant: 4),
        ]
        NSLayoutConstraint.activate(pathBarTop)
        splitButtonWidth = splitButton.widthAnchor.constraint(equalToConstant: 22)
        stackButtonWidth = stackButton.widthAnchor.constraint(equalToConstant: 22)
        NSLayoutConstraint.activate([
            pathBar.heightAnchor.constraint(equalToConstant: 26),
            navStack.leadingAnchor.constraint(equalTo: navRow.leadingAnchor, constant: 10),
            navStack.centerYAnchor.constraint(equalTo: row2, constant: -15),
            newFolderButton.leadingAnchor.constraint(greaterThanOrEqualTo: navStack.trailingAnchor, constant: 12),
            newFolderButton.trailingAnchor.constraint(equalTo: viewButtons.leadingAnchor, constant: -10),
            newFolderButton.centerYAnchor.constraint(equalTo: row2, constant: -15),
            newFolderButton.widthAnchor.constraint(equalToConstant: 22),
            viewButtons.trailingAnchor.constraint(equalTo: splitButton.leadingAnchor, constant: -6),
            viewButtons.centerYAnchor.constraint(equalTo: row2, constant: -15),
            splitButton.trailingAnchor.constraint(equalTo: stackButton.leadingAnchor, constant: -2),
            splitButton.centerYAnchor.constraint(equalTo: row2, constant: -15),
            splitButtonWidth!,
            stackButton.trailingAnchor.constraint(equalTo: search.field.leadingAnchor, constant: -8),
            stackButton.centerYAnchor.constraint(equalTo: row2, constant: -15),
            stackButtonWidth!,
            search.field.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -6),
            search.field.centerYAnchor.constraint(equalTo: row2, constant: -15),
            closeButton.trailingAnchor.constraint(equalTo: navRow.trailingAnchor, constant: -6),
            closeButton.centerYAnchor.constraint(equalTo: row2, constant: -15),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            search.field.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
        searchMinWidth = search.field.widthAnchor.constraint(greaterThanOrEqualToConstant: 90)
        searchMinWidth.isActive = true
        applySplitButtons()
        // alpha.139: the Elvis wordmark on the button row, just after Back / Forward / Up; behind them when narrow
        elvisMark.translatesAutoresizingMaskIntoConstraints = false
        elvisMark.isHidden = true
        let markAfterButtons = elvisMark.leadingAnchor.constraint(equalTo: navStack.trailingAnchor, constant: 8)
        markAfterButtons.priority = .defaultLow
        let markInside = elvisMark.trailingAnchor.constraint(lessThanOrEqualTo: navRow.trailingAnchor, constant: -4)
        markInside.priority = NSLayoutConstraint.Priority(900)
        NSLayoutConstraint.activate([
            elvisMark.bottomAnchor.constraint(equalTo: navRow.bottomAnchor, constant: -2),   // alpha.143: 2 points up (user)
            elvisMark.heightAnchor.constraint(equalToConstant: 30),
            elvisMark.widthAnchor.constraint(equalToConstant: (30 * 1.16 * ElvisWatermark.aspect).rounded()),
            elvisMark.leadingAnchor.constraint(greaterThanOrEqualTo: navRow.leadingAnchor, constant: 2),
            markAfterButtons, markInside,
        ])

        statusBar.addSubview(statusLabel)
        statusBar.addSubview(problemButton)
        backgroundSpinner.style = .spinning
        backgroundSpinner.controlSize = .small
        backgroundSpinner.isIndeterminate = true
        backgroundSpinner.isDisplayedWhenStopped = false
        backgroundSpinner.toolTip = "Checking this folder on the server in the background (the list shown is the one remembered from last time; it updates by itself if anything changed)"
        backgroundSpinner.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(backgroundSpinner)
        for sp in [loadingSpinner, thumbSpinner] {
            sp.style = .spinning
            sp.isIndeterminate = true
            sp.isDisplayedWhenStopped = false
            sp.translatesAutoresizingMaskIntoConstraints = false
        }
        loadingSpinner.controlSize = .regular
        thumbSpinner.controlSize = .small
        thumbSpinner.toolTip = "Making thumbnails"
        statusBar.addSubview(thumbSpinner)
        activityLight.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(activityLight)
        NSLayoutConstraint.activate([
            thumbSpinner.trailingAnchor.constraint(equalTo: backgroundSpinner.leadingAnchor, constant: -6),
            thumbSpinner.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            thumbSpinner.widthAnchor.constraint(equalToConstant: 14),
            thumbSpinner.heightAnchor.constraint(equalToConstant: 14),
        ])
        moveEarlier = makeButton("\u{25C0}", self, #selector(movePaneEarlier(_:)), tip: "Swap this pane with the one before it in its row (above it in a column)")
        moveLater = makeButton("\u{25B6}", self, #selector(movePaneLater(_:)), tip: "Swap this pane with the one after it in its row (below it in a column)")
        statusBar.addSubview(moveEarlier)
        statusBar.addSubview(moveLater)
        includeLabel.font = NSFont.systemFont(ofSize: 11)
        includePopup.controlSize = .small
        includePopup.font = NSFont.systemFont(ofSize: 11)
        includePopup.isBordered = false
        includePopup.toolTip = "What the Contact Sheet shows: folders, photos and each file type here"
        // alpha.108: the Update badge (hidden unless a new PhotoLab is on the share) sits left of the include popup.
        let updateBadge = UpdateBadge()
        // alpha.143 (user): "Dirs Only" in the list view - folders (and collections) only.
        dirsOnlyBox.controlSize = .small
        dirsOnlyBox.font = NSFont.systemFont(ofSize: 11)
        dirsOnlyBox.target = self
        dirsOnlyBox.action = #selector(dirsOnlyClicked(_:))
        dirsOnlyBox.state = dirsOnly ? .on : .off
        dirsOnlyBox.toolTip = "Show folders (and Elvis collections) only, no files"
        includeStack = NSStackView(views: [updateBadge, dirsOnlyBox, includeLabel, includePopup])
        includeStack.orientation = .horizontal
        includeStack.spacing = 2
        includeStack.setCustomSpacing(10, after: updateBadge)
        includeStack.translatesAutoresizingMaskIntoConstraints = false
        includeLabel.isHidden = true
        includePopup.isHidden = true
        statusBar.addSubview(includeStack)
        problemButton.target = self
        problemButton.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        problemButton.translatesAutoresizingMaskIntoConstraints = false
        moveEarlier.translatesAutoresizingMaskIntoConstraints = false
        moveLater.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            activityLight.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 8),
            activityLight.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            activityLight.widthAnchor.constraint(equalToConstant: 10),
            activityLight.heightAnchor.constraint(equalToConstant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: activityLight.trailingAnchor, constant: 6),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            problemButton.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: 12),
            problemButton.trailingAnchor.constraint(equalTo: includeStack.leadingAnchor, constant: -8),
            includeStack.trailingAnchor.constraint(equalTo: backgroundSpinner.leadingAnchor, constant: -8),
            includeStack.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            backgroundSpinner.trailingAnchor.constraint(equalTo: moveEarlier.leadingAnchor, constant: -8),
            backgroundSpinner.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            backgroundSpinner.widthAnchor.constraint(equalToConstant: 14),
            backgroundSpinner.heightAnchor.constraint(equalToConstant: 14),
            problemButton.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            moveEarlier.trailingAnchor.constraint(equalTo: moveLater.leadingAnchor, constant: -4),
            moveEarlier.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            moveLater.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -8),
            moveLater.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])
        statusLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)

        tabBar.delegate = self
        let wantWide = search.field.widthAnchor.constraint(equalToConstant: 220)
        wantWide.priority = NSLayoutConstraint.Priority(rawValue: 250)
        wantWide.isActive = true
        pathBar.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 300), for: .horizontal)
        contentGlassHost.translatesAutoresizingMaskIntoConstraints = false
        mainPane.addSubview(contentGlassHost)
        // PhotoLab: the filter bar (Cmd-F) under the search bar; the path bar's own row above the status
        // bar when Settings put it at the bottom.
        filterBar.isBar = true
        filterField.placeholderString = "Filter names (Esc clears)"
        filterField.scrollsSideways()
        filterField.sendsSearchStringImmediately = true
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        filterField.delegate = self
        filterField.translatesAutoresizingMaskIntoConstraints = false
        filterBar.addSubview(filterField)
        pathRow.isBar = true
        filterBar.isHidden = true
        for v in [tabBar, navRow, search.bar, filterBar, photoBar, list.scroll, gridScroll, elvisSideHost, pathRow, statusBar] as [NSView] {
            mainPane.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        elvisSideWidth = elvisSideHost.widthAnchor.constraint(equalToConstant: 0)
        elvisSideWidth.isActive = true
        tabBarHeight = tabBar.heightAnchor.constraint(equalToConstant: 0)
        navRowHeight = navRow.heightAnchor.constraint(equalToConstant: 62)
        photoBarHeight = photoBar.heightAnchor.constraint(equalToConstant: 0)
        filterBarHeight = filterBar.heightAnchor.constraint(equalToConstant: 0)
        pathRowHeight = pathRow.heightAnchor.constraint(equalToConstant: 0)
        pathBarBottom = [
            pathBar.leadingAnchor.constraint(equalTo: pathRow.leadingAnchor, constant: 8),
            pathBar.trailingAnchor.constraint(equalTo: pathRow.trailingAnchor, constant: -8),
            pathBar.centerYAnchor.constraint(equalTo: pathRow.centerYAnchor),
        ]
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: mainPane.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            tabBarHeight,
            navRow.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            navRow.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            navRow.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            navRowHeight,
            search.bar.topAnchor.constraint(equalTo: navRow.bottomAnchor),
            search.bar.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            search.bar.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            search.heightConstraint,
            filterBar.topAnchor.constraint(equalTo: search.bar.bottomAnchor),
            filterBar.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            filterBar.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            filterBarHeight,
            filterField.leadingAnchor.constraint(equalTo: filterBar.leadingAnchor, constant: 8),
            filterField.trailingAnchor.constraint(equalTo: filterBar.trailingAnchor, constant: -8),
            filterField.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            photoBar.topAnchor.constraint(equalTo: filterBar.bottomAnchor),
            photoBar.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            photoBar.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            photoBarHeight,
            list.scroll.topAnchor.constraint(equalTo: photoBar.bottomAnchor),
            gridScroll.topAnchor.constraint(equalTo: list.scroll.topAnchor),
            gridScroll.leadingAnchor.constraint(equalTo: list.scroll.leadingAnchor),
            gridScroll.trailingAnchor.constraint(equalTo: list.scroll.trailingAnchor),
            gridScroll.bottomAnchor.constraint(equalTo: list.scroll.bottomAnchor),
            contentGlassHost.topAnchor.constraint(equalTo: list.scroll.topAnchor),
            contentGlassHost.bottomAnchor.constraint(equalTo: list.scroll.bottomAnchor),
            contentGlassHost.leadingAnchor.constraint(equalTo: list.scroll.leadingAnchor),
            contentGlassHost.trailingAnchor.constraint(equalTo: list.scroll.trailingAnchor),
            list.scroll.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            list.scroll.trailingAnchor.constraint(equalTo: elvisSideHost.leadingAnchor),
            elvisSideHost.topAnchor.constraint(equalTo: list.scroll.topAnchor),
            elvisSideHost.bottomAnchor.constraint(equalTo: list.scroll.bottomAnchor),
            elvisSideHost.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            list.scroll.bottomAnchor.constraint(equalTo: pathRow.topAnchor),
            pathRow.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            pathRow.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            pathRow.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            pathRowHeight,
            statusBar.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: mainPane.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 24),
        ])

        mainPane.addSubview(photoOutline)
        photoOutline.translatesAutoresizingMaskIntoConstraints = false
        photoOutline.isHidden = true
        NSLayoutConstraint.activate([
            photoOutline.topAnchor.constraint(equalTo: gridScroll.topAnchor),
            photoOutline.bottomAnchor.constraint(equalTo: gridScroll.bottomAnchor),
            photoOutline.leadingAnchor.constraint(equalTo: gridScroll.leadingAnchor),
            photoOutline.trailingAnchor.constraint(equalTo: gridScroll.trailingAnchor),
        ])

        // alpha.139: the Elvis-blue line along the top of an Elvis pane
        mainPane.addSubview(elvisLine)
        elvisLine.translatesAutoresizingMaskIntoConstraints = false
        elvisLine.isHidden = true
        NSLayoutConstraint.activate([
            elvisLine.topAnchor.constraint(equalTo: mainPane.topAnchor),
            elvisLine.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            elvisLine.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
            elvisLine.heightAnchor.constraint(equalToConstant: 2),
        ])

        // 0.16: the dim veil / focus glow covers the whole pane; clicks go through it.
        mainPane.addSubview(paneOverlay)
        paneOverlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            paneOverlay.topAnchor.constraint(equalTo: mainPane.topAnchor),
            paneOverlay.bottomAnchor.constraint(equalTo: mainPane.bottomAnchor),
            paneOverlay.leadingAnchor.constraint(equalTo: mainPane.leadingAnchor),
            paneOverlay.trailingAnchor.constraint(equalTo: mainPane.trailingAnchor),
        ])

        overlay.alignment = .center
        overlay.isHidden = true
        overlay.maximumNumberOfLines = 4
        overlay.lineBreakMode = .byWordWrapping
        mainPane.addSubview(overlay)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            overlay.centerXAnchor.constraint(equalTo: list.scroll.centerXAnchor),
            overlay.centerYAnchor.constraint(equalTo: list.scroll.centerYAnchor),
            overlay.widthAnchor.constraint(lessThanOrEqualTo: list.scroll.widthAnchor, constant: -40),
        ])
        factsBar.translatesAutoresizingMaskIntoConstraints = false
        mainPane.addSubview(factsBar)
        NSLayoutConstraint.activate([
            factsBar.topAnchor.constraint(equalTo: gridScroll.topAnchor),
            factsBar.leadingAnchor.constraint(equalTo: gridScroll.leadingAnchor),
            factsBar.trailingAnchor.constraint(equalTo: gridScroll.trailingAnchor),
            factsBar.heightAnchor.constraint(equalToConstant: 3),
        ])
        mainPane.addSubview(loadingSpinner)
        NSLayoutConstraint.activate([
            loadingSpinner.centerXAnchor.constraint(equalTo: list.scroll.centerXAnchor),
            loadingSpinner.bottomAnchor.constraint(equalTo: overlay.topAnchor, constant: -10),
        ])
        reconnectButton.target = self
        reconnectButton.isHidden = true
        mainPane.addSubview(reconnectButton)
        reconnectButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            reconnectButton.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            reconnectButton.topAnchor.constraint(equalTo: overlay.bottomAnchor, constant: 14),
        ])

        list.table.actions = self
        list.sheetSource = { [weak self] in self }
        navRow.onMouseDownInEmptyPart = { [weak self] e in self?.barMouseDown(e) ?? false }
        tabBar.onMouseDownInEmptyPart = navRow.onMouseDownInEmptyPart
        setUpBarDrops()
        list.table.onFocus = { [weak self] in self?.tookFocus() }
        list.table.onOptionClick = { [weak self] row in
            guard let s = self, let n = s.list.table.item(atRow: row) as? FileNode, n.entry.isFolderLike else { return false }
            s.openInNewPane(n.entry)
            return true
        }
        grid.onOptionClick = { [weak self] e in
            guard let s = self, e.isFolderLike else { return false }
            s.openInNewPane(e)
            return true
        }
        grid.onFocus = { [weak self] in self?.tookFocus() }
        list.onLoaded = { [weak self] in self?.listLoaded() }
        list.resultsDropFolder = { [weak self] in self?.dropFolder }      // alpha.143
        list.onRowsChanged = { [weak self] in self?.updateStatus() }
        list.factsProvider = { [weak self] p in self?.photoFacts[p] }
        list.onBackgroundCheck = { [weak self] on in self?.backgroundCheck(on) }
        list.holdReloads = { [weak self] in self?.inlineEditor != nil }
        list.onSelectionChanged = { [weak self] in
            guard let s = self else { return }
            s.updateStatus()
            s.updateInspector()
            if !s.syncingSelection && s.viewMode != "list" { s.grid.setSelection(paths: s.list.selectedPaths()) }
            MetaEditWindow.selectionChanged(in: s)
            ElvisTools.selectionChanged(in: s)      // alpha.139: the pane's Elvis Tools follow
        }
        list.onRootsChanged = { [weak self] in self?.refreshGrid() }
        list.onOpen = { [weak self] e in self?.openClicked(e) }
        list.onFolderGone = { [weak self] p in self?.folderGone(p) }
        list.onFolderRenamed = { [weak self] old, new in self?.followRename(from: old, to: new) }
        search.onSearch = { [weak self] in self?.startSearch() }
        search.onStop = { [weak self] in self?.stopSearch() }
        search.onClear = { [weak self] in self?.endSearchUI() }
        // The search options appear with the first letter typed, so scope, kind, size and so on can be
        // set before the search starts (Enter or Search starts it). Cleared again before searching: hidden.
        search.onTextChanged = { [weak self] text in
            guard let s = self else { return }
            if !text.isEmpty {
                if !s.search.isShown && !ElvisCatalog.isElvis(s.currentPath) { s.search.show(true) }
            } else if !s.list.resultsMode && !s.search.running && s.search.isShown {
                s.search.show(false)
            }
        }
        setUpGrid()
        Elvis.setUpPane(self)               // alpha.136/138: Elvis lists load more as they scroll, in Elvis's order

    }

    /// Called once the window has its final frame (after placement).
    func finishLayout() {
        list.fitColumns()
    }

    private func observe() {
        let nc = NotificationCenter.default
        // alpha.81: metadata written by any pane: other tabs' kept stars and details for those files go.
        // alpha.96 (user): a folder renamed in another pane or window - this pane stays in it, under its new name
        observers.append(nc.addObserver(forName: .photoLabPathRenamed, object: nil, queue: .main) { [weak self] n in
            guard let from = n.userInfo?["from"] as? String, let to = n.userInfo?["to"] as? String else { return }
            self?.followRename(from: from, to: to)
        })
        observers.append(nc.addObserver(forName: .photoLabKeptStale, object: nil, queue: .main) { [weak self] n in
            if let files = n.userInfo?["files"] as? [String] { self?.forgetKept(files: files) }
        })
        list.onDrop = { [weak self] paths, dest, move in self?.dropFiles(paths, into: dest, move: move) }
        list.onGoTo = { [weak self] path, isDir in self?.goToShared(path, isDir: isDir) }
        list.onMovedAway = { [weak self] in guard let s = self else { return }; s.refreshList(select: []) }
        list.onDraggedToTrash = { [weak self] paths in self?.trashDragged(paths) }
        // Files were dropped somewhere: panes showing a folder that changed reload it (the watcher would
        // too, but it is paused on some network shares).
        // alpha.57: pictures written by a plugin or a face tool - if they are here, just their details are read again.
        observers.append(nc.addObserver(forName: .photoLabFilesWritten, object: nil, queue: .main) { [weak self] n in
            if let files = n.userInfo?["files"] as? [String] { self?.forgetKept(files: files) }
            guard let s = self, !s.list.resultsMode, let files = n.userInfo?["files"] as? [String] else { return }
            let here = s.currentPath
            let mine = files.filter { Paths.parent($0) == here || (s.recursiveRoot != nil && Paths.isInside($0, root: here)) }
            if !mine.isEmpty { s.refreshFacts(files: mine) }
        })
        observers.append(nc.addObserver(forName: .findFoldersChanged, object: nil, queue: .main) { [weak self] n in
            self?.forgetKept(folders: (n.userInfo?["folders"] as? [String] ?? []) + [n.userInfo?["into"] as? String].compactMap { $0 })
            guard let s = self, (n.object as? BrowserPane) !== s else { return }
            // alpha.41: Photography mode with Subfolders on - items moved into its tree: read the tree again
            // (moved-out items already left the view at once).
            if let root = s.recursiveRoot, let into = n.userInfo?["into"] as? String,
                into == root || Paths.isInside(into, root: root) {
                s.startRecursive()
                return
            }
            guard !s.list.resultsMode, let folders = n.userInfo?["folders"] as? [String] else { return }
            let here = s.currentPath
            if folders.contains(where: { $0 == here || Paths.isInside($0, root: here) }) {
                s.refreshList(select: s.list.selectedPaths())
            }
        })
        // alpha.31: moved items leave the pane that shows them at once (its reload follows).
        observers.append(nc.addObserver(forName: .findItemsMoved, object: nil, queue: .main) { [weak self] n in
            if let paths = n.userInfo?["paths"] as? [String] { self?.forgetKept(files: paths) }
            guard let s = self, let paths = n.userInfo?["paths"] as? [String] else { return }
            // The stars and labels already read stay (they are kept per picture) - not read again.
            let before = s.keepFactsOnReload
            s.keepFactsOnReload = true
            let k = s.list.dropMoved(Set(paths))
            if k == 0 { s.keepFactsOnReload = before }
            if k > 0 { App.log.info("DROP-T \(k) moved item(s) taken off a pane at once") }
        })
        observers.append(nc.addObserver(forName: .findThemeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyTheme()
        })
        observers.append(nc.addObserver(forName: .photoLabSplitSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applySplitButtons()
        })
        observers.append(nc.addObserver(forName: CustomIcons.changed, object: nil, queue: .main) { [weak self] _ in
            self?.list.table.reloadData()      // alpha.84: custom icons
            self?.grid.needsDisplay = true
        })
        observers.append(nc.addObserver(forName: .findPrefsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let s = self else { return }
            s.photoBar.refreshColorClassMenu()
            s.grid.needsDisplay = true
            s.list.spec.foldersFirst = Prefs.foldersFirst
            if s.lastFolderSizeOption != Prefs.folderSizeSignature {
                s.lastFolderSizeOption = Prefs.folderSizeSignature
                s.list.folderSizeOptionChanged()
                return
            }
            // alpha.51 (user: no needless IO): most settings change only how things look - the rows are
            // sorted and drawn again from memory. Only showing / hiding hidden files reads the folder again.
            if s.lastShowHidden == Prefs.showHidden {
                s.list.resort()
                s.list.table.reloadData()
                s.refreshGrid()
                return
            }
            s.lastShowHidden = Prefs.showHidden
            s.list.reload(showHidden: Prefs.showHidden)
        })
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        mainPane.fillColor = tm.background
        navRow.fillColor = tm.sidebar
        elvisMark.behind = tm.sidebar        // alpha.139: black or white letters by the bar's brightness
        paneOverlay.needsDisplay = true
        statusBar.needsDisplay = true
        navRow.bottomLine = isFocused && (host?.panes.count ?? 1) > 1 ? tm.accent : tm.separator
        closeButton.attributedTitle = attributed("\u{24E7}", font: NSFont.systemFont(ofSize: 14), color: tm.secondaryText)
        closeButton.isHidden = (host?.panes.count ?? 1) < 2
        moveEarlier.applyTheme("\u{25C0}")
        moveLater.applyTheme("\u{25B6}")
        moveEarlier.isHidden = (host?.panes.count ?? 1) < 2
        moveLater.isHidden = (host?.panes.count ?? 1) < 2
        statusBar.fillColor = tm.sidebar
        statusBar.topLine = tm.separator
        statusLabel.font = tm.smallFont
        statusLabel.textColor = tm.secondaryText
        includeLabel.textColor = tm.secondaryText
        includeLabel.font = tm.smallFont
        overlay.font = tm.font
        overlay.textColor = tm.secondaryText
        backButton.applyTheme("\u{2190}")
        forwardButton.applyTheme("\u{2192}")
        upButton.applyTheme("\u{2191}")
        updateNavButtons()
        pathBar.applyTheme()
        search.applyTheme()
        list.applyTheme()
        photoBar.applyTheme()
        gridScroll.backgroundColor = tm.background
        applyContentGlass()
        grid.needsDisplay = true
        updateTabBar()
        updateStatus()
    }

    // MARK: Tabs

    func saveTabState() {
        stopRecursiveWatch()                  // alpha.89: the tab's own watch takes over (startTabWatch)
        guard active < tabs.count else { return }
        let t = tabs[active]
        t.selection = list.resultsMode && !list.virtualFolder ? [] : list.selectedPaths()   // alpha.154: an Elvis or Archives folder keeps it
        t.keptElvis = keepElvisView()
        if !list.loading && ftpBrowser == nil {
            t.scroll = (t.path, viewMode, viewMode == "list" ? list.scrollY : gridScroll.contentView.bounds.origin.y)
        }
        // alpha.81: the Contact Sheet keeps what it shows, so coming back reads nothing.
        t.forgetKept()
        guard viewMode == "photo", ftpBrowser == nil, !isEmptySheet else { return }
        if let root = recursiveRoot {
            if isContactSheet && t.recursive && root == t.path && list.resultsMode && !list.loading && !recursiveFolders.isEmpty {
                t.keptRecursive = (list.rootEntries, searchStatus, recursiveFolders)
                t.kept = KeptListing(path: t.path, result: FolderReadResult(), stamp: nil)
            }
        } else if let k = list.keptListing, k.path == t.path {
            t.kept = k
        }
        if t.kept != nil {
            t.facts = photoFacts
            t.factsSig = photoFactsFolder
            startTabWatch(t, folders: t.keptRecursive?.folders ?? [t.path])
        }
    }

    /// Tabs watched while not shown, per pane, and folders per tab (each folder is an open handle - on a
    /// share, one waiting request at the server). Beyond these a tab keeps nothing and is read normally
    /// when it comes back.
    static let maxTabWatches = 12
    static let maxTabFolders = 400

    private func startTabWatch(_ t: BrowserTab, folders: [String]) {
        if tabs.filter({ $0.watchSet != nil }).count >= BrowserPane.maxTabWatches || folders.count > BrowserPane.maxTabFolders {
            t.forgetKept()
            return
        }
        t.changed = false
        let token = t.watchToken
        let label = Paths.lastComponent(t.path)
        let ws = FolderWatchSet(limit: folders.count) { [weak t] _ in
            DispatchQueue.main.async {
                guard let t = t, t.watchToken == token else { return }
                t.changed = true
                t.stopWatch()                  // one notice is enough: read when the tab comes back
                Log.shared?.debug("Tab watch: \(label) changed while not shown")
            }
        }
        t.watchSet = ws
        ws.addLater(folders) { [weak t] failed in
            if failed.isEmpty { return }
            DispatchQueue.main.async {
                guard let t = t, t.watchToken == token else { return }
                t.changed = true               // can't be watched: read when it comes back
                t.stopWatch()
            }
        }
    }

    /// alpha.88: the folders the current Subfolders view read (PhotoTreeSummary.folderPaths).
    var recursiveFolders: [String] = []
    /// alpha.89: while a Subfolders view is shown, every folder of its tree is watched; a folder that reports
    /// is listed again and only its pictures change in the view (BrowserPhoto.startRecursiveWatch).
    var recursiveWatch: FolderWatchSet?
    var recursiveChanged = Set<String>()
    /// Shown after the status when the tree could not be watched ("Refresh to update").
    var recursiveWatchNote = ""

    /// alpha.81: a Subfolders tab coming back - its tree's pictures shown again (set by showTab).
    var pendingRecursiveRestore: (entries: [FileEntry], status: String, folders: [String], facts: [String: PhotoFacts], sig: String)?

    /// alpha.81: files or folders changed (here, by another pane or Mac): tabs not shown now that kept them
    /// forget what they kept (read normally when they come back).
    func forgetKept(files: [String] = [], folders: [String] = []) {
        let places = Set(files.map { Paths.parent($0) } + folders)
        if places.isEmpty { return }
        for (i, t) in tabs.enumerated() where i != active && t.kept != nil {
            let deep = t.keptRecursive != nil
            if places.contains(where: { $0 == t.path || (deep && Paths.isInside($0, root: t.path)) }) { t.forgetKept() }
        }
    }

    private func showTab(_ i: Int, select: [String]) {
        guard i >= 0 && i < tabs.count else { return }
        active = i
        let t = tabs[i]
        endSearchUI(reload: false)
        // alpha.118: FTP is per tab. Another tab's FTP view comes down (its connection stays open)...
        if let s = shownFTP, s !== t.ftp {
            hideFTPView(s)
            if t.ftp == nil { applyViewMode(focus: false) }
        }
        // ... and an FTP tab shows its own server again, as it was left (nothing is read).
        if let b = t.ftp {
            if recursiveRoot != nil { stopRecursive(reload: false) }
            if shownFTP !== b { showFTPView(b) }
            ftpChanged()
            updateNavButtons()
            return
        }
        // alpha.80: contact sheet tabs keep their own "with all subfolders".
        if isContactSheet { setContactSheetRecursive(t.recursive, folderShown: false) }
        let sel = select.isEmpty ? t.selection : select.map { Paths.join(t.path, $0) }
        // alpha.81: what the tab kept is shown again without reading; then only the folder's date is checked
        // (Auto rescan: the whole folder). A Subfolders tab is not checked (Cmd-R reads its tree again).
        var kept: KeptListing? = nil
        var check = KeptCheck.full
        // alpha.143 (user): an Elvis tab is asked again (its Subfolders view is one quick query; the memory held
        // only the folder's own listing, so the pictures were missing).
        if viewMode == "photo", ftpBrowser == nil, !ElvisCatalog.isElvis(t.path), let k = t.kept, k.path == t.path {
            if let r = t.keptRecursive {
                // alpha.88: its tree's folders were watched - shown again unless one reported a change.
                if isContactSheet && t.recursive && !Prefs.autoRescan && !t.changed {
                    kept = k
                    check = .none
                    pendingRecursiveRestore = (r.entries, r.status, r.folders, t.facts ?? [:], t.factsSig)
                }
            } else if !(isContactSheet && t.recursive) {
                kept = k
                // alpha.82 (user: black or white): Auto rescan reads the folder again; otherwise only when its
                // watcher reported a change while the tab was away.
                check = Prefs.autoRescan || t.changed ? .full : .none
            }
        }
        if kept != nil {
            photoFacts = t.facts ?? [:]
            photoFactsFolder = t.factsSig
        }
        t.forgetKept()
        // alpha.125 (user): the tab's own scroll position comes back with it.
        list.pendingScrollY = nil
        pendingScroll = nil
        if let s = t.scroll, s.path == t.path, s.mode == viewMode {
            if viewMode == "list" { list.pendingScrollY = s.y } else { pendingScroll = (t.path, s.y); gridShownPath = "" }
        }
        let keptElvis = t.keptElvis
        t.keptElvis = nil
        var restored: KeptElvis? = nil
        if let k = keptElvis, restoreElvisView(k) {
            restored = k                    // alpha.154 (user): as it was left; nothing asked of Elvis
        } else {
            list.load(t.path, selectPaths: sel, showHidden: Prefs.showHidden, kept: kept, check: check)
            showLoadingSoon()
        }
        pathBar.setPath(t.path)
        if isFocused { host?.paneChangedFolder(self) }
        updateTabBar()
        updateNavButtons()
        updateTitle()
        if let k = restored, k.kind == .search, let title = k.title { window?.title = title }
    }

    func updateTabBar() {
        let titles = tabs.map { $0.ftp.map { "FTP - " + $0.title } ?? ($0.path == BrowserPane.emptySheet ? "Empty" : ArchiveCatalog.isArchive($0.path) ? ArchiveCatalog.shared.title($0.path)
            : ElvisCatalog.isElvis($0.path) ? ElvisCatalog.shared.title($0.path)
            : (Paths.lastComponent($0.path) == "/" ? "Computer" : Paths.lastComponent($0.path))) }
        tabBar.setTabs(titles, active: active, elvis: tabs.map { $0.ftp == nil && ElvisCatalog.isElvis($0.path) })
        // A contact sheet window always shows its tabs (they name the folders); an empty one has none.
        let show = tabs.count > 1 || (isContactSheet && !isEmptySheet)
        tabBarHeight.constant = show ? 28 : 0
        tabBar.isHidden = !show
    }

    func newTab(path: String) {
        saveTabState()
        let t = BrowserTab(path: path)
        t.recursive = isContactSheet && path != BrowserPane.emptySheet && active < tabs.count && tabs[active].recursive   // a copy of this tab
        tabs.insert(t, at: active + 1)
        showTab(active + 1, select: [])
    }

    // MARK: Reopening (0.13)

    /// This pane as saved for the next start of Find.
    func savedState(size: Double) -> SavedPane {
        return SavedPane(tabs: tabs.map { SavedTab(path: $0.path, recursive: $0.recursive ? true : nil) },
                         active: active, viewMode: viewMode, size: size, dirsOnly: dirsOnly ? true : nil)
    }

    /// Put back saved tabs. The pane was made showing the active tab's folder, so nothing is read twice.
    func restoreTabs(_ paths: [String], active a: Int) {
        guard !paths.isEmpty, a >= 0, a < paths.count else { return }
        let current = tabs.isEmpty ? nil : tabs[active]
        tabs = paths.enumerated().map { i, p in (i == a && current?.path == p) ? current! : BrowserTab(path: p) }
        active = a
        if tabs[a].path != current?.path { showTab(a, select: []) } else { updateTabBar(); updateNavButtons() }
    }

    /// alpha.81: a reopened combo window's tabs get their Subfolders back (the active one applied now).
    func restoreRecursive(_ flags: [Bool]) {
        guard flags.count == tabs.count else { return }
        for (t, f) in zip(tabs, flags) { t.recursive = f }   // alpha.105: kept in List too, used in a sheet
        guard isContactSheet else { return }
        if active < tabs.count && tabs[active].recursive && !isEmptySheet {
            showContactSheet(currentPath, select: [], newTab: false, recursive: true)
        }
    }

    /// Put back a saved view mode without changing the default for new windows.
    func restoreViewMode(_ mode: String) {
        // alpha.106: "sheet" (alpha.100-105) and "grid" are the Contact Sheet ("photo") too.
        let m = mode == "grid" || mode == "sheet" ? "photo" : mode
        guard ["list", "photo"].contains(m), m != viewMode else { return }
        viewMode = m
        applyViewMode(focus: false)
    }

    // MARK: Drag and dock (alpha.101, docs/LAYOUT.md 5)

    /// What this pane carries to another place: its tabs (Subfolders as a sheet), the front one, its view.
    func cargo() -> PaneCargo {
        saveTabState()
        return PaneCargo(tabs: tabs.map { $0.path }, recursive: tabs.map { $0.recursive },
                         active: active, mode: viewMode)
    }

    /// One tab, with this pane's view.
    func cargo(tab i: Int) -> PaneCargo? {
        guard i >= 0 && i < tabs.count else { return nil }
        if i == active { saveTabState() }
        return PaneCargo(tabs: [tabs[i].path], recursive: [tabs[i].recursive], active: 0,
                         mode: viewMode)
    }

    /// A new pane takes what another one carried.
    func apply(_ c: PaneCargo) {
        guard !c.tabs.isEmpty else { return }
        restoreTabs(c.tabs, active: max(0, min(c.active, c.tabs.count - 1)))
        restoreViewMode(c.mode)
        restoreRecursive(c.recursive)                     // alpha.105: kept by every tab, used in a sheet
    }

    /// Tabs dropped on this pane's bar join it at `index` (nil: after the front tab), in this pane's view: a
    /// Subfolders sheet tab joining a list shows its top folder. The dropped front tab is shown.
    func acceptTabs(_ c: PaneCargo, at index: Int?) {
        guard ftpBrowser == nil, !c.tabs.isEmpty else { NSSound.beep(); return }
        saveTabState()
        let new = c.tabs.enumerated().map { i, path -> BrowserTab in
            let t = BrowserTab(path: path)
            t.recursive = i < c.recursive.count && c.recursive[i]   // alpha.105: unused outside a sheet
            return t
        }
        if tabs.count == 1 && isEmptySheet {
            tabs[0].forgetKept()
            tabs = new
            showTab(max(0, min(c.active, new.count - 1)), select: [])
        } else {
            let at = max(0, min(index ?? active + 1, tabs.count))
            tabs.insert(contentsOf: new, at: at)
            showTab(at + max(0, min(c.active, new.count - 1)), select: [])
        }
        window?.makeKeyAndOrderFront(nil)
        host?.focus(self)
        window?.makeFirstResponder(focusView)
        App.log.info("Tabs joined a pane: \(new.count)")
    }

    /// A tab dragged along its own bar: from `i` to the gap `gap` (0 = before the first tab).
    func moveTab(_ i: Int, toGap gap: Int) {
        guard i >= 0 && i < tabs.count else { return }
        let j = max(0, min(gap > i ? gap - 1 : gap, tabs.count - 1))
        if j == i { return }
        let shown = tabs[active]
        let t = tabs.remove(at: i)
        tabs.insert(t, at: j)
        active = tabs.firstIndex(where: { $0 === shown }) ?? active
        updateTabBar()
    }

    /// The pane's bar (tabs and the row under them), where tabs dropped on it join it.
    var barRect: NSRect {
        return tabBar.isHidden ? navRow.frame : navRow.frame.union(tabBar.frame)
    }

    /// The gap in the tab bar nearest a point in the window (nil: no tab bar shown).
    func tabGap(atWindowPoint p: NSPoint) -> Int? {
        guard !tabBar.isHidden else { return nil }
        return tabBar.gap(at: tabBar.convert(p, from: nil))
    }

    func tabBarDrag(_ index: Int, event: NSEvent) {
        guard index < tabs.count, tabs[index].ftp == nil else { return }
        let title = Paths.lastComponent(tabs[index].path)
        WindowDocking.shared.track(.tab(self, index), title: title.isEmpty ? "Tab" : title)
    }

    /// The pane's bar pressed where there is no control: a click focuses the pane, a drag moves it
    /// (docs/LAYOUT.md 5). A floating sheet's bar is not a handle: the window's title bar moves it.
    private func barMouseDown(_ event: NSEvent) -> Bool {
        guard let w = window, !hasFTPTab, host?.isCombo != true else { return false }
        let start = event.locationInWindow
        while let e = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { tookFocus(); return true }
            let p = e.locationInWindow
            if abs(p.x - start.x) > 5 || abs(p.y - start.y) > 5 {
                WindowDocking.shared.track(.pane(self), title: folderTitle)
                return true
            }
        }
        return true
    }

    // MARK: Files dropped on the tab bar or the pane's bar (alpha.105, user)
    // Dropped files and folders open as tabs - never a copy or a move (the drop answers "generic" or "link",
    // so a source treating it as a move removes nothing). The path bar's folders keep their own drop
    // (copy / move into that folder): they are drop targets of their own, in front of the bar.

    static let maxDropTabs = 20
    private var barDropSaved: (NSColor, NSColor)?

    private func setUpBarDrops() {
        for v in [navRow, tabBar] as [FillView] {
            v.registerForDraggedTypes([.fileURL])
            v.onDragOver = { [weak self] info in self?.barDropOperation(info) ?? [] }
            v.onDragExit = { [weak self] in self?.highlightBar(false) }
            v.onDrop = { [weak self] info in self?.barDrop(info) ?? false }
        }
    }

    private func barDropOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard ftpBrowser == nil, !FileDrag.paths(info).isEmpty else { highlightBar(false); return [] }
        let mask = FileDrag.sourceMask(info)
        let op: NSDragOperation = mask.contains(.generic) ? .generic : mask.contains(.link) ? .link : mask.contains(.copy) ? .copy : []
        highlightBar(!op.isEmpty)
        return op
    }

    /// The whole bar (tabs and the row under them) lit while files hover over it.
    private func highlightBar(_ on: Bool) {
        if on, barDropSaved == nil {
            barDropSaved = (navRow.fillColor, tabBar.fillColor)
            let c = ThemeManager.shared.selection.withAlphaComponent(0.55)
            navRow.fillColor = c
            tabBar.fillColor = c
        } else if !on, let saved = barDropSaved {
            navRow.fillColor = saved.0
            tabBar.fillColor = saved.1
            barDropSaved = nil
        }
    }

    private func barDrop(_ info: NSDraggingInfo) -> Bool {
        highlightBar(false)
        guard ftpBrowser == nil else { return false }
        let items = FileDrag.items(info)
        guard !items.isEmpty else { return false }
        var gap: Int? = nil
        if !tabBar.isHidden {
            let p = tabBar.convert(FileDrag.location(info), from: nil)
            if tabBar.bounds.contains(p) { gap = tabBar.gap(at: p) }
        }
        openDroppedAsTabs(items, at: gap)
        return true
    }

    /// Folders: a tab each; files: their folder, one tab per folder, the files selected. Folder or file comes
    /// from the drag; only items it does not say are looked at (lstat, off the main thread). A folder already
    /// open in a tab: that tab. At most 20 tabs per drop.
    func openDroppedAsTabs(_ items: [(path: String, isDir: Bool?)], at gap: Int?) {
        let unknown = items.filter { $0.isDir == nil }.map { $0.path }
        let finish: ([String: Bool]) -> Void = { [weak self] dirs in
            guard let s = self else { return }
            var groups: [(folder: String, select: [String])] = []
            for it in items {
                let isDir = (it.isDir ?? dirs[it.path] ?? false) && !ComboPlaces.isPackage(Paths.lastComponent(it.path))
                if isDir {
                    groups.append((it.path, []))
                } else {
                    let parent = Paths.parent(it.path)
                    if let i = groups.firstIndex(where: { $0.folder == parent && !$0.select.isEmpty }) {
                        groups[i].select.append(Paths.lastComponent(it.path))
                    } else {
                        groups.append((parent, [Paths.lastComponent(it.path)]))
                    }
                }
            }
            let left = groups.count - BrowserPane.maxDropTabs
            s.openAsTabs(Array(groups.prefix(BrowserPane.maxDropTabs)), at: gap)
            if left > 0 {
                DispatchQueue.main.async {
                    s.showMessage("\(BrowserPane.maxDropTabs) tabs opened", "The drop held \(groups.count) folders; the first \(BrowserPane.maxDropTabs) were opened as tabs. Nothing was copied or moved.", style: .informational)
                }
            }
        }
        if unknown.isEmpty { finish([:]); return }
        DispatchQueue.global(qos: .userInitiated).async {
            var dirs: [String: Bool] = [:]
            for p in unknown.prefix(200) {
                var e: Int32 = 0
                dirs[p] = Sys.statInfo(p, &e)?.isDirectory ?? false
            }
            DispatchQueue.main.async { finish(dirs) }
        }
    }

    /// New tabs at `gap` (nil: after the front tab), in this pane's view; only the one brought to the front is
    /// read. The first new tab comes to the front - or, when every folder was open already, the first of those.
    func openAsTabs(_ groups: [(folder: String, select: [String])], at gap: Int?) {
        guard ftpBrowser == nil, !groups.isEmpty, active < tabs.count else { return }
        saveTabState()
        var at = max(0, min(gap ?? active + 1, tabs.count))
        // alpha.107: an empty tab in front is replaced by what is dropped (when anything new comes).
        if isEmptySheet, groups.contains(where: { g in !tabs.contains { $0.path == g.folder } }) {
            tabs[active].forgetKept()
            tabs.remove(at: active)
            at = active
        }
        var firstNew: (BrowserTab, [String])?
        var firstOld: (BrowserTab, [String])?
        for g in groups {
            if let old = tabs.first(where: { $0.path == g.folder && (!isContactSheet || !$0.recursive) }) {
                if firstOld == nil { firstOld = (old, g.select) }
                continue
            }
            let t = BrowserTab(path: g.folder)
            t.selection = g.select.map { Paths.join(g.folder, $0) }
            tabs.insert(t, at: at)
            at += 1
            if firstNew == nil { firstNew = (t, g.select) }
        }
        if let pick = firstNew ?? firstOld, let i = tabs.firstIndex(where: { $0 === pick.0 }) {
            showTab(i, select: pick.1)
        } else {
            updateTabBar()
        }
        window?.makeKeyAndOrderFront(nil)
        host?.focus(self)
        window?.makeFirstResponder(focusView)
        App.log.info("Dropped on a pane's bar: \(groups.count) folder(s) as tabs")
    }

    // MARK: Undocking (alpha.93, user)

    /// The active tab in a window of its own (with this pane's view); the tab leaves this pane. With one
    /// tab, the whole pane moves (when the window has other panes).
    @objc func moveTabToNewWindow(_ sender: Any?) {
        guard ftpBrowser == nil, host?.isCombo != true, let ad = NSApp.delegate as? AppDelegate else { NSSound.beep(); return }
        if tabs.count < 2 { movePaneToNewWindow(sender); return }
        saveTabState()
        let path = currentPath, mode = viewMode, i = active
        if isContactSheet {
            // alpha.100: a docked Contact Sheet's tab becomes a floating sheet of its own.
            ad.newFloatingSheet(tabs: [path], recursive: [tabs[i].recursive], active: 0)
            tabBarClose(i)
            App.log.info("Contact Sheet tab moved to a new floating sheet")
            return
        }
        let c = ad.newWindow(path: path)
        c.pane.restoreViewMode(mode)
        placeUndocked(c)
        tabBarClose(i)
        App.log.info("Tab moved to a new window")
    }

    /// This pane (its tabs, history of tabs and view) in a window of its own; it leaves this window.
    @objc func movePaneToNewWindow(_ sender: Any?) {
        guard !hasFTPTab, let h = host, !h.isCombo, h.panes.count > 1, let ad = NSApp.delegate as? AppDelegate else {
            NSSound.beep(); return
        }
        saveTabState()
        let st = savedState(size: 0)
        guard !st.tabs.isEmpty else { NSSound.beep(); return }
        let a = min(max(0, st.active), st.tabs.count - 1)
        if isContactSheet {
            // alpha.100: a docked Contact Sheet comes out as a floating sheet (a second one if one is open).
            ad.newFloatingSheet(tabs: st.tabs.map { $0.path }, recursive: st.tabs.map { $0.recursive == true }, active: a)
            h.closePane(self)
            App.log.info("Contact Sheet pane moved to a new floating sheet")
            return
        }
        let c = ad.newWindow(path: st.tabs[a].path)
        c.pane.restoreTabs(st.tabs.map { $0.path }, active: a)
        c.pane.restoreViewMode(st.viewMode)
        placeUndocked(c)
        h.closePane(self)
        App.log.info("Pane moved to a new window")
    }

    /// The new window a little down and right of this one, the same size.
    private func placeUndocked(_ c: BrowserWindowController) {
        guard let f = view.window?.frame, let w = c.window else { return }
        w.setFrame(NSRect(x: f.minX + 40, y: f.minY - 40, width: f.width, height: f.height), display: true)
        w.makeKeyAndOrderFront(nil)
    }

    func tabBarSelect(_ index: Int) {
        // alpha.125 (user): a click on a tab focuses its pane too (before, the pane that had the focus kept it).
        if index != active {
            saveTabState()
            showTab(index, select: [])
        }
        host?.focus(self)
        if window?.firstResponder !== focusView { window?.makeFirstResponder(focusView) }
    }

    func tabBarClose(_ index: Int) {
        guard index >= 0 && index < tabs.count else { return }
        if tabs.count == 1 && isContactSheet && !isEmptySheet {
            // alpha.80 (combo) / alpha.107 (user, every Contact Sheet): the last tab closed leaves an empty
            // Contact Sheet; closing that one closes the pane (or the window).
            for t in tabs { t.forgetKept() }
            tabs = [BrowserTab(path: BrowserPane.emptySheet)]
            showTab(0, select: [])
            return
        }
        if tabs.count == 1 {
            // Last tab: close this pane, or the window if it is the only pane.
            if let h = host, h.panes.count > 1 { h.closePane(self) } else { window?.performClose(nil) }
            return
        }
        saveTabState()
        tabs[index].forgetKept()
        if let b = tabs[index].ftp { endFTP(b); tabs[index].ftp = nil }   // alpha.118: its view comes down in showTab
        tabs.remove(at: index)
        var next = active
        if index < active { next = active - 1 } else if index == active { next = min(index, tabs.count - 1) }
        showTab(next, select: [])
    }

    /// The + button and Cmd-T. alpha.107 (user): in a Contact Sheet, a new empty tab (it takes the first
    /// folder dropped or opened into it); in a list, a copy of this tab's folder, as before.
    func tabBarNew() {
        newTab(path: isContactSheet ? BrowserPane.emptySheet : currentPath)
    }

    // MARK: Navigation

    /// alpha.84 (Comm): show a path sent from another PhotoLab here - a folder opened, a file's folder
    /// opened with the file selected. Nothing is read here; the listing does that, off the main thread.
    func goToShared(_ path: String, isDir: Bool) {
        let dir = isDir ? path : Paths.parent(path)
        let select = isDir ? [] : [Paths.lastComponent(path)]
        App.log.info("COMM a sent path shown in a pane")
        if isContactSheet { showContactSheet(dir, select: select, newTab: false) } else { navigate(to: dir, select: select) }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Go to a folder in the current tab.
    func navigate(to path: String, select: [String] = [], addHistory: Bool = true) {
        StallWatch.mark("going to \(path) (from \(currentPath))")
        // 0.17.2: a favourite that is a folder on an FTP server.
        if FTPFavorite.isFavorite(path) { openFTPFavorite(path); return }
        // A local folder chosen while the pane shows an FTP server: back to local folders.
        if isFTP { leaveFTP(reload: false) }
        endSearchUI(reload: false)
        let tab = tabs[active]
        if path == tab.path {
            list.load(path, select: select, showHidden: Prefs.showHidden)
            return
        }
        saveTabState()
        rememberScroll()
        if !list.filterText.isEmpty || !filterBar.isHidden { closeFilter(focusList: false) }   // a filter belongs to one folder
        if addHistory {
            tab.back.append(tab.path)
            if tab.back.count > 100 { tab.back.removeFirst() }
            tab.forward.removeAll()
        }
        tab.path = path
        tab.selection = []
        // alpha.106 (user): going into another folder turns the tab's Subfolders off (no surprise trees).
        if tab.recursive || subfoldersOn {
            tab.recursive = false
            setContactSheetRecursive(false, folderShown: false)
        }
        restoreScroll(for: path)
        list.load(path, select: select, showHidden: Prefs.showHidden)
        showLoadingSoon()
        pathBar.setPath(path)
        if !VirtualPlaces.isVirtual(path) && path != BrowserPane.emptySheet { Prefs.noteVisit(path) }   // alpha.22: Archives stay out of Recent / Frequent
        if isFocused { host?.paneChangedFolder(self) }
        updateNavButtons()
        updateTabBar()
        updateTitle()
    }

    @objc func goBack(_ sender: Any?) {
        if let b = ftpBrowser {
            // FTP: the previous FTP folder; at the first one, back to this pane's local folder.
            if !b.goBack() { leaveFTP(reload: true) }
            return
        }
        let tab = tabs[active]
        guard let prev = tab.back.popLast() else { NSSound.beep(); return }
        let from = tab.path
        tab.forward.append(from)
        navigate(to: prev, select: [Paths.lastComponent(from)], addHistory: false)
    }

    @objc func goForward(_ sender: Any?) {
        if let b = ftpBrowser { b.goForward(); return }
        let tab = tabs[active]
        guard let next = tab.forward.popLast() else { NSSound.beep(); return }
        tab.back.append(tab.path)
        navigate(to: next, addHistory: false)
    }

    @objc func goUp(_ sender: Any?) {
        if let tv = window?.firstResponder as? NSTextView {
            tv.moveToBeginningOfDocument(nil)
            return
        }
        if let b = ftpBrowser { b.goUp(); return }
        let p = currentPath
        // 1.0.0-alpha.26 (user): Up ends at the top of Archives (all indexes), not the disk.
        if p == "/" || p == ArchiveCatalog.root || p == ElvisCatalog.root || p == BrowserPane.emptySheet { NSSound.beep(); return }
        navigate(to: Paths.parent(p), select: [Paths.lastComponent(p)])
    }

    private func updateNavButtons() {
        guard active < tabs.count else { return }
        let inElvis = ElvisCatalog.isElvis(currentPath) && ftpBrowser == nil      // alpha.139: Elvis's look
        if elvisMark.isHidden == inElvis {
            elvisMark.isHidden = !inElvis; elvisLine.isHidden = !inElvis
            applySetsSetting()           // alpha.149: Elvis never combines RAW + JPEG + XMP in the list
        }
        // alpha.143: the pane's own Elvis Tools (made the first time it shows Elvis)
        if inElvis && elvisSide == nil { elvisSide = ElvisPaneTools(pane: self, host: elvisSideHost, width: elvisSideWidth) }
        elvisSide?.apply(inElvis: inElvis)
        archiveButton.isHidden = !ArchiveCatalog.isArchive(currentPath) || isFTP
        if let b = ftpBrowser {
            backButton.isEnabled = true
            forwardButton.isEnabled = b.canGoForward
            upButton.isEnabled = !b.path.isEmpty
            return
        }
        backButton.isEnabled = !tabs[active].back.isEmpty
        forwardButton.isEnabled = !tabs[active].forward.isEmpty
        upButton.isEnabled = currentPath != "/" && currentPath != ArchiveCatalog.root && currentPath != ElvisCatalog.root
    }

    /// Window title for this pane's folder ("title" itself belongs to NSViewController).
    var folderTitle: String {
        if let b = ftpBrowser { return b.title }
        let p = currentPath
        if ArchiveCatalog.isArchive(p) { return ArchiveCatalog.shared.title(p) }
        if ElvisCatalog.isElvis(p) { return ElvisCatalog.shared.title(p) }
        if p == BrowserPane.emptySheet { return "PhotoLab" }
        return p == "/" ? "Computer" : Paths.lastComponent(p)
    }

    func updateTitle() {
        if isFocused { host?.paneTitleChanged(self) }
    }

    /// 1.0.0-alpha.6: files dropped on a path bar folder.
    func pathBarDrop(_ paths: [String], into folder: String, move: Bool) {
        dropFiles(paths, into: folder, move: move)
    }

    func pathBarNavigate(_ path: String) {
        if let b = ftpBrowser, path.hasPrefix("ftp-crumb:") { b.crumbClicked(path); return }
        if BrowserPane.commandClick && !path.hasPrefix("ftp-crumb:") { openInNewWindow(path); return }
        navigate(to: path)
    }

    /// Typed path: checked off the main thread (network paths can be slow), then opened.
    func pathBarSubmit(_ text: String) {
        // A network address (\\server\share, smb://..., an IP address), as in Windows Explorer.
        if let addr = NetworkAddress.parse(text) {
            openNetworkAddress(addr)
            return
        }
        let p = Paths.normalize(text, home: NSHomeDirectory())
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var e: Int32 = 0
            let info = Sys.statInfo(p, &e)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let i = info {
                    if i.isDirectory {
                        s.navigate(to: p)
                    } else {
                        s.navigate(to: Paths.parent(p), select: [Paths.lastComponent(p)])
                    }
                    s.window?.makeFirstResponder(s.focusView)
                } else {
                    s.showMessage("Can't go to \"\(p)\"", "\(Sys.errorText(e)) (code \(e)).")
                }
            }
        }
    }


    /// Before a volume is ejected: leave it (every tab), so Find doesn't keep it busy.
    /// alpha.174: also asked when Finder ejects it, so a pane that has nothing to do with it is left alone.
    func leaveVolume(_ root: String) {
        guard tabs.contains(where: { Paths.isInside($0.path, root: root) || Paths.isInside(root, root: $0.path) }) else { return }
        stopSearch()
        list.quickLook.close()
        if Paths.isInside(currentPath, root: root), factsProgress.done < factsProgress.total {
            PhotoFactsStore.shared.cancel()
            factsProgress = (0, 0)
            photoFactsFolder = ""
        }
        let home = NSHomeDirectory()
        for (i, t) in tabs.enumerated() where t.path == root || Paths.isInside(t.path, root: root) {
            if i == active {
                navigate(to: home)
            } else {
                t.forgetKept()
                t.path = home
                t.selection = []
            }
        }
        if list.resultsMode { endSearchUI() }
        updateTabBar()
    }


    /// alpha.96 (user): the folder this pane shows (or one it is inside) was renamed - in another pane or
    /// window, or in Finder. The pane stays where it is under the new name: same selection, same scroll,
    /// same open folders; its tabs' Back / Forward follow too. Nothing is navigated away from.
    func followRename(from old: String, to new: String) {
        let prefix = old + "/"
        func moved(_ p: String) -> String? {
            if p == old { return new }
            if p.hasPrefix(prefix) { return new + String(p.dropFirst(old.count)) }
            return nil
        }
        for (k, t) in tabs.enumerated() {
            t.back = t.back.map { moved($0) ?? $0 }
            t.forward = t.forward.map { moved($0) ?? $0 }
            guard let np = moved(t.path) else { continue }
            if k != active || list.resultsMode {
                t.path = np
                t.forgetKept()
                continue
            }
            let sel = list.selectedPaths().compactMap { moved($0) }.filter { Paths.parent($0) == np }.map { Paths.lastComponent($0) }
            rememberScroll()
            for key in ["L:", "G:"] { if let y = scrollMemory[key + t.path] { scrollMemory[key + np] = y } }
            list.carryExpansion(from: old, to: new)
            t.path = np
            t.forgetKept()
            restoreScroll(for: np)
            list.load(np, select: sel, showHidden: Prefs.showHidden)
            pathBar.setPath(np)
            if isFocused { host?.paneChangedFolder(self) }
            updateNavButtons()
            updateTabBar()
            updateTitle()
            Log.shared?.info("RENAME the folder shown was renamed; the pane stays in it")
        }
    }

    private func folderGone(_ p: String) {
        guard p == currentPath else { return }
        // On a network share, "gone" may mean the server went away rather than the folder being deleted.
        // Check the share itself in the background (never on the main thread).
        if VolumeRegistry.shared.treatAsNetwork(p) {
            let root = VolumeRegistry.volumeRoot(p)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var e: Int32 = 0
                let rootThere = Sys.statInfo(root, &e) != nil && Paths.parent(root) == "/Volumes"
                let stillMounted = rootThere && Sys.statInfo(root, &e)?.device != Sys.statInfo("/Volumes", &e)?.device
                DispatchQueue.main.async {
                    guard let s = self, s.currentPath == p else { return }
                    if stillMounted {
                        s.folderReallyGone(p)
                    } else {
                        s.markDisconnected(root, reason: "the share is no longer mounted")
                    }
                }
            }
            return
        }
        folderReallyGone(p)
    }

    private func folderReallyGone(_ p: String) {
        // Review #19 (alpha.124): the nearest folder that still exists is looked for off the main thread (a share).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var up = Paths.parent(p)
            while up != "/" && !Sys.exists(up) { up = Paths.parent(up) }
            DispatchQueue.main.async {
                guard let s = self else { return }
                Log.shared?.info("Folder moved or deleted while shown: \(p); going to \(up)")
                s.navigate(to: up)
                s.showMessage("The folder \"\(Paths.lastComponent(p))\" was moved or deleted.", "PhotoLab went to the nearest folder that still exists: \(up)")
            }
        }
    }

    // MARK: Quick Look and inspector

    /// Edit > Copy Info as Text (also on the right-click menu): numbered plain lines for AutoType,
    /// for the selected items (or the current folder), including photo metadata.
    @objc func copyInfoAsText(_ sender: Any?) {
        let selected = list.selectedEntries()
        let folder = currentPath
        statusLabel.stringValue = "Collecting info\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Review #19 (alpha.124): the current folder's own details are read here, off the main thread.
            var found = selected
            if found.isEmpty {
                var err: Int32 = 0
                if let e = FileEntry.make(path: folder, err: &err) { found = [e] }
            }
            let entries = found
            if entries.isEmpty { DispatchQueue.main.async { self?.updateStatus() }; return }
            let limited = Array(entries.prefix(200))
            var all: [MetaSection] = []
            for e in limited { all += InspectorController.allSections(for: e) }
            let text = InspectorController.numberedText(all)
            DispatchQueue.main.async {
                guard let s = self else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                let more = entries.count > limited.count ? " (first \(limited.count) of \(entries.count))" : ""
                s.statusLabel.stringValue = "Copied info for \(limited.count) item\(limited.count == 1 ? "" : "s")\(more) as plain text"
                Log.shared?.info("Copy Info as Text: \(limited.count) items")
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak s] in s?.updateStatus() }
            }
        }
    }

    @objc func fastPreview(_ sender: Any?) {
        if window?.firstResponder !== focusView { window?.makeFirstResponder(focusView) }
        list.quickLook.close()
        FastPreview.shared.toggle(for: list)
    }

    @objc func quickLook(_ sender: Any?) {
        FastPreview.shared.close()
        // The panel asks the focused view for its items, so the list must have focus.
        if window?.firstResponder !== focusView { window?.makeFirstResponder(focusView) }
        list.quickLook.toggle()
    }


    /// Remember how far down the current folder was scrolled (list and grid separately).
    func rememberScroll() {
        guard active < tabs.count, !list.resultsMode else { return }
        let p = tabs[active].path
        if viewMode == "list" {
            scrollMemory["L:" + p] = list.scrollY
        } else {
            scrollMemory["G:" + p] = gridScroll.contentView.bounds.origin.y
        }
        if scrollMemory.count > 1000 { scrollMemory.removeAll() }
    }

    /// Ask for the remembered scroll position of `path` to be restored once it has loaded.
    func restoreScroll(for path: String) {
        list.pendingScrollY = nil
        pendingScroll = nil
        if viewMode == "list" {
            if let y = scrollMemory["L:" + path] { list.pendingScrollY = y }
        } else if let y = scrollMemory["G:" + path] {
            pendingScroll = (path, y)
        }
    }

    /// The view that takes the keyboard: the list, or the thumbnail grid.
    var focusView: NSView {
        if let b = ftpBrowser { return b.table }
        return viewMode == "list" ? list.table : grid
    }

    func setStatusText(_ s: String) {
        statusLabel.stringValue = s
    }

    /// The window's inspector follows the focused pane.
    func updateInspector() {
        if isFocused { host?.updateInspector() }
    }

    // MARK: Status

    private func listLoaded() {
        updateInspector()
        if let p = pendingInlineRename, !list.loading, list.node(forPath: p) != nil {
            pendingInlineRename = nil
            let entry = list.node(forPath: p)!.entry
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                if s.viewMode != "list" { s.refreshGrid() }
                s.beginInlineRename(entry)
            }
        }
        let r = list.result
        let shareRoot = VolumeRegistry.volumeRoot(currentPath)
        let shareNotMounted = shareRoot != "/" && !VolumeRegistry.shared.isMounted(shareRoot) && VolumeRegistry.shared.remountURL(currentPath) != nil
            || shareRoot != "/" && !VolumeRegistry.shared.isMounted(shareRoot) && Prefs.savedServers.contains(where: { $0.parsed?.share?.lowercased() == Paths.lastComponent(shareRoot).lowercased() })
        if let fe = r.folderError, !list.resultsMode, fe.code == ENOENT && shareNotMounted {
            // A share that isn't connected (e.g. a window reopened before its server connected).
            markDisconnected(shareRoot, reason: "not connected")
            updateStatus()
            return
        }
        if let fe = r.folderError, !list.resultsMode, NetErrors.isConnectionLost(fe.code), VolumeRegistry.shared.treatAsNetwork(currentPath) {
            // The server stopped answering while this folder was read.
            markDisconnected(VolumeRegistry.volumeRoot(currentPath), reason: "\(fe.reason) (code \(fe.code))")
            updateStatus()
            return
        }
        if disconnectedRoot != nil && r.folderError == nil {
            clearDisconnected()
        }
        if let fe = r.folderError {
            overlay.stringValue = "Can't open this folder.\n\(fe.reason) (code \(fe.code))"
            overlay.textColor = ThemeManager.shared.warning
            overlay.isHidden = false
        } else if list.rootCount == 0 && !list.loading {
            if list.resultsMode {
                // alpha.80: the combo window's empty contact sheet says how to fill it.
                if isEmptySheet {
                    overlay.stringValue = "Double-click a folder or a favourite on the left to open it here."
                    overlay.textColor = ThemeManager.shared.secondaryText
                    overlay.isHidden = false
                } else {
                    overlay.isHidden = true
                }
                updateStatus()
                return
            }
            overlay.stringValue = r.hiddenSkipped > 0 ? "No visible items (\(r.hiddenSkipped) hidden)" : "This folder is empty"
            overlay.textColor = ThemeManager.shared.secondaryText
            overlay.isHidden = false
        } else {
            overlay.isHidden = true
        }
        updateStatus()
        if list.resultsMode {
            // alpha.154 (user): an Elvis folder (listed like results) with Subfolders on - its whole tree, one
            // Elvis query (it showed only the folder's own items when its tab came back)
            if list.virtualFolder && ElvisCatalog.isElvis(currentPath) && subfoldersOn && viewMode == "photo" && r.folderError == nil {
                recursiveRoot = nil
                DispatchQueue.main.async { [weak self] in self?.recursiveAfterLoad() }
            }
            return
        }
        // 0.16: Photography mode with Include subfolders: this folder's whole tree.
        if r.folderError == nil && subfoldersOn && viewMode == "photo" {
            recursiveRoot = nil
            DispatchQueue.main.async { [weak self] in self?.recursiveAfterLoad() }
        }
        let p = currentPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let free = Volumes.freeSpace(p)
            DispatchQueue.main.async {
                guard let s = self, s.currentPath == p else { return }
                s.freeSpaceText = free.map { Listing.sizeText($0) + " available" } ?? ""
                s.updateStatus()
            }
        }
    }

    /// A temporary message in the status bar (the next updateStatus replaces it).
    func statusLabelText(_ t: String) {
        statusLabel.stringValue = t
    }

    /// 0.17.4: Glass behind this pane's list, thumbnails and FTP list (Settings > Appearance).
    func applyContentGlass() {
        let tm = ThemeManager.shared
        let g = Finish.contentGlass
        if contentGlass == nil { contentGlass = GlassBacking(in: contentGlassHost) }
        contentGlassHost.isHidden = g <= 0
        contentGlass?.apply(base: tm.background, strength: g)
        list.applyTheme()
        gridScroll.drawsBackground = g <= 0
        grid.glassBehind = g > 0
        grid.needsDisplay = true
        ftpBrowser?.applyTheme()
    }

    /// Background checks (network shares): the spinner turns while any is running.
    func backgroundCheck(_ on: Bool) {
        backgroundChecks = max(0, backgroundChecks + (on ? 1 : -1))
        setSpinner(backgroundChecks > 0 || (ftpBrowser?.refreshing ?? false))
    }

    /// 0.18.10: pictures of this pane whose ratings / colour classes are still being written behind.
    func metadataWriting(_ delta: Int) {
        backgroundWrites = max(0, backgroundWrites + delta)
        setSpinner(backgroundChecks > 0 || (ftpBrowser?.refreshing ?? false))
    }

    private func setSpinner(_ on: Bool) {
        let any = on || backgroundWrites > 0
        backgroundSpinner.toolTip = backgroundWrites > 0
            ? "Writing \(backgroundWrites) picture\(backgroundWrites == 1 ? "" : "s")' ratings / colour classes in the background (you can go on working; PhotoLab finishes them before it quits)"
            : "Checking this folder on the server in the background (the list shown is the one remembered from last time; it updates by itself if anything changed)"
        if any { backgroundSpinner.startAnimation(nil) } else { backgroundSpinner.stopAnimation(nil) }
    }

    /// PhotoLab: "Reading <folder>..." with a spinner when a folder takes a moment and nothing shows yet.
    func showLoadingSoon() {
        let ticket = currentPath
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let s = self, s.currentPath == ticket, s.list.loading, s.list.rootCount == 0, s.ftpBrowser == nil else { return }
            let name = ArchiveCatalog.isArchive(ticket) ? ArchiveCatalog.shared.title(ticket)
                : ElvisCatalog.isElvis(ticket) ? ElvisCatalog.shared.title(ticket) : Paths.lastComponent(ticket)
            s.overlay.stringValue = "Reading \(name)\u{2026}"
            s.overlay.textColor = ThemeManager.shared.secondaryText
            s.overlay.isHidden = false
            s.loadingSpinner.startAnimation(nil)
            s.loadingShown = true
        }
    }
    private var loadingShown = false

    /// alpha.102: a short note in the status bar at once (e.g. a big drop being prepared); nil = the usual text.
    func statusNote(_ text: String?) {
        if let t = text { statusLabel.stringValue = t } else { updateStatus() }
    }

    func updateStatus() {
        if loadingShown && (!list.loading || list.rootCount > 0) {
            loadingShown = false
            loadingSpinner.stopAnimation(nil)
            if overlay.stringValue.hasPrefix("Reading ") { overlay.isHidden = true }
        }
        if let b = ftpBrowser {
            setSpinner(b.refreshing || b.busy)
            statusLabel.textColor = ThemeManager.shared.secondaryText
            statusLabel.stringValue = b.status
            problemButton.isHidden = true
            updateNavButtons()
            return
        }
        if list.virtualFolder {
            // 1.0.0-alpha.22 Archives: what the index says about this folder.
            statusLabel.textColor = ThemeManager.shared.secondaryText
            statusLabel.stringValue = list.virtualStatus
            let sel = list.table.selectedRowIndexes.count
            if sel > 0 { statusLabel.stringValue += "  \u{00B7}  \(sel) selected" }
            problemButton.isHidden = true
            updateNavButtons()
            return
        }
        if list.resultsMode {
            let tm = ThemeManager.shared
            statusLabel.stringValue = searchStatus
            let sel = list.table.selectedRowIndexes.count
            if sel > 0 { statusLabel.stringValue += "  \u{00B7}  \(sel) selected" }
            if let s = lastSummary, searchEngine == nil {
                problemButton.isHidden = false
                problemButton.attributedTitle = attributed(s.isComplete ? "Search details" : "What wasn't searched \u{2014} details",
                                                           font: tm.smallFont, color: s.isComplete ? tm.accent : tm.warning)
                statusLabel.textColor = s.isComplete ? tm.secondaryText : tm.warning
            } else {
                problemButton.isHidden = true
                statusLabel.textColor = tm.secondaryText
            }
            return
        }
        statusLabel.textColor = ThemeManager.shared.secondaryText
        let r = list.result
        var parts: [String] = []
        if list.loading {
            parts.append("Loading\u{2026} \(list.rootCount) items so far")
        } else {
            // 0.18.15: in the list, the items shown - with opened folders' contents - and, when that differs,
            // how many are in this folder itself.
            let shown = viewMode == "list" ? list.table.numberOfRows : list.rootCount
            let sc = list.setCounts
            if list.groupSets && sc.sets > 0 && shown == list.rootCount {
                // PhotoLab: "7 items (1 set, 9 total)"
                parts.append("\(shown) item\(shown == 1 ? "" : "s") (\(sc.sets) set\(sc.sets == 1 ? "" : "s"), \(sc.files) total)")
            } else if viewMode == "photo" && (photoFilter.isActive || !include.isDefault) {
                // alpha.93 (user): with a filter on, how many are shown next to the total
                let n = grid.entries.count
                parts.append("\(n) of \(list.rootCount) item\(list.rootCount == 1 ? "" : "s") shown")
            } else {
                parts.append("\(shown) item\(shown == 1 ? "" : "s")" + (shown != list.rootCount ? " shown (\(list.rootCount) in this folder)" : ""))
            }
        }
        let sel = list.table.selectedRowIndexes.count
        if sel > 0 { parts.append("\(sel) selected") }
        if r.hiddenSkipped > 0 { parts.append("\(r.hiddenSkipped) hidden") }
        if !list.filterText.isEmpty { parts.insert("filter \u{201C}\(list.filterText)\u{201D}", at: min(1, parts.count)) }
        if !freeSpaceText.isEmpty { parts.append(freeSpaceText) }
        statusLabel.stringValue = parts.joined(separator: "  \u{00B7}  ")
        let tm = ThemeManager.shared
        let probs = r.problems.count + (r.folderError == nil ? 0 : 1)
        if probs > 0 && !list.loading {
            problemButton.isHidden = false
            problemButton.attributedTitle = attributed("\(probs) problem\(probs == 1 ? "" : "s") \u{2014} details", font: tm.smallFont, color: tm.warning)
        } else {
            problemButton.isHidden = true
        }
    }

    @objc func showProblems(_ sender: Any?) {
        if list.resultsMode, let s = lastSummary {
            showSearchReport(s)
            return
        }
        let r = list.result
        var lines: [String] = []
        if let fe = r.folderError { lines.append("Folder: \(fe.reason) (code \(fe.code))") }
        for p in r.problems.prefix(40) { lines.append("\(Paths.lastComponent(p.path)): \(p.reason)") }
        if r.problems.count > 40 { lines.append("\u{2026} and \(r.problems.count - 40) more (see the log)") }
        for p in r.problems { Log.shared?.warn("Unreadable item \(p.path): \(p.reason) (code \(p.code))") }
        showMessage("Some items in this folder could not be read", lines.joined(separator: "\n"))
    }

    func showMessage(_ title: String, _ info: String, style: NSAlert.Style = .warning) {
        let a = ThemedAlert()
        a.messageText = title
        // alpha.40: never taller than the screen - a long text is cut (the details are in the log).
        var lines = info.components(separatedBy: "\n")
        if lines.count > 20 { lines = Array(lines.prefix(18)) + ["\u{2026} (\(lines.count - 18) more lines in the log)"] }
        var text = lines.joined(separator: "\n")
        if text.count > 2000 { text = String(text.prefix(1990)) + "\u{2026}" }
        a.informativeText = text
        a.alertStyle = style
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    // MARK: Table actions

    func tableRename() { renameSelected(nil) }
    func tableOpen() { openSelected(nil) }
    func tableGoUp() { goUp(nil) }
    func tableContextMenu() -> NSMenu? { return buildContextMenu() }
    func tableExpandAll() { list.expandSelectedRecursively() }
    func tableCollapseAll() { list.collapseSelectedRecursively() }

    // MARK: Focus and lifecycle

    /// The list or grid of this pane got the keyboard.
    func tookFocus() {
        host?.focus(self)
    }

    func setFocused(_ f: Bool) {
        if isFocused == f { return }
        isFocused = f
        paneOverlay.focused = f
        let tm = ThemeManager.shared
        navRow.bottomLine = f && (host?.panes.count ?? 1) > 1 ? tm.accent : tm.separator
        navRow.needsDisplay = true
    }

    func panesChanged() {
        let tm = ThemeManager.shared
        paneOverlay.several = (host?.panes.count ?? 1) > 1
        paneOverlay.focused = isFocused
        closeButton.isHidden = (host?.panes.count ?? 1) < 2
        let n = host?.panes.count ?? 1
        let can = host?.canMove(self) ?? (earlier: false, later: false)   // alpha.101: within its own split
        moveEarlier.isHidden = n < 2
        moveLater.isHidden = n < 2
        moveEarlier.isEnabled = can.earlier
        moveLater.isEnabled = can.later
        navRow.bottomLine = isFocused && (host?.panes.count ?? 1) > 1 ? tm.accent : tm.separator
        navRow.needsDisplay = true
    }

    /// The split-box buttons: a new pane at the start folder (Option-click: at this pane's folder), to the
    /// right of this one or under it (alpha.101: only this pane is split; the others keep their places).
    @objc func openNewPane(_ sender: Any?) {
        let alt = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        host?.addPane(path: alt ? currentPath : Prefs.startPath, after: self, stacked: false)
    }

    @objc func openNewPaneStacked(_ sender: Any?) {
        let alt = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        host?.addPane(path: alt ? currentPath : Prefs.startPath, after: self, stacked: true)
    }

    @objc func movePaneEarlier(_ sender: Any?) { host?.movePane(self, by: -1) }
    @objc func movePaneLater(_ sender: Any?) { host?.movePane(self, by: 1) }

    @objc func closePaneCommand(_ sender: Any?) {
        host?.closePane(self)
    }

    /// Narrowest useful width: 10 characters of a name plus the visible columns at their narrowest
    /// (and room for the pane's own path bar, view buttons and search field).
    var minimumWidth: CGFloat {
        return max(360, list.minimumUsefulWidth)
    }

    // An FTP pane disables the menu commands that would act on its hidden local list (0.16).
    #if swift(>=4.2)
    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { return paneAllows(menuItem) }
    #else
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { return paneAllows(menuItem) }
    #endif

    /// Stop everything before the pane is removed.
    func teardown() {
        for t in tabs { t.stopWatch() }       // alpha.82: tabs' folder watchers
        stopRecursiveWatch()
        searchEngine?.cancel()
        for b in tabs.compactMap({ $0.ftp }) {   // alpha.118: every tab's FTP server
            b.stopRequested = true
            b.table.delegate = nil
            b.table.dataSource = nil
            b.onChange = nil
        }
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        if let o = sortObserver { NotificationCenter.default.removeObserver(o); sortObserver = nil }
        list.shutdown()
        grid.shutdown()
        ExifToolKeeper.paneLeftPhotography("\(ObjectIdentifier(self).hashValue)")
        isClosed = true
    }

    // MARK: Undo / redo menu commands (used if the window doesn't handle undo: itself)

    @objc func undo(_ sender: Any?) {
        if let tv = window?.firstResponder as? NSTextView, let um = tv.undoManager, um.canUndo {
            um.undo()
            return
        }
        if undoStack.canUndo { undoStack.undo() } else { NSSound.beep() }
    }

    @objc func redo(_ sender: Any?) {
        if undoStack.canRedo { undoStack.redo() } else { NSSound.beep() }
    }
}

