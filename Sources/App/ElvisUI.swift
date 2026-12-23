// ElvisUI.swift
// 1.0.0-alpha.134 Elvis in PhotoLab, read-only (PLAN.md Decision Log 2026-12-08 "Elvis").
//
// PhotoLab's own browsing does the work, as for Archives: the sidebar row "Elvis" and Go > Elvis go to the
// virtual place /.photolab-elvis (ElvisCatalog); the list and the Contact Sheet load its folders and
// collections from Elvis (VirtualFolderSource); thumbnails and the Space preview are Elvis's own renditions
// (ImageMeta); the search field runs Elvis's query language; the inspector shows Elvis's metadata.
// Nothing here can change anything in Elvis: the one client (Core/ElvisClient.swift) knows no such service.
//
// Logging in: on the first visit. The login asks for user name and password, shows the server it is about
// to use (Settings > Elvis), and keeps both in memory only (never on disk or in the Keychain). Without the
// field definitions (imported in Settings > Elvis) PhotoLab does not log in.

import AppKit

/// Archives and Elvis behind the list's one virtual-folder hook.
final class VirtualPlaces: VirtualFolderSource {
    static let shared = VirtualPlaces()
    private var sources: [VirtualFolderSource] = []

    func add(_ s: VirtualFolderSource) { sources.append(s) }

    /// A place that is not on any disk (Archives, Elvis): read-only, its entries are not files.
    static func isVirtual(_ p: String) -> Bool { return ArchiveCatalog.isArchive(p) || ElvisCatalog.isElvis(p) }

    func handles(_ path: String) -> Bool { return sources.contains { $0.handles(path) } }

    func list(_ path: String, completion: @escaping ([FileEntry], String) -> Void) {
        guard let s = sources.first(where: { $0.handles(path) }) else { completion([], ""); return }
        s.list(path, completion: completion)
    }

    func displayPath(_ path: String) -> String {
        return sources.first(where: { $0.handles(path) })?.displayPath(path) ?? path
    }
}

enum Elvis {
    static let source = ElvisFolders()
    static let queue = DispatchQueue(label: "photolab.elvis", qos: .userInitiated, attributes: .concurrent)

    // Settings (they travel with Export PhotoLab Data; the login never does)
    static let serverKey = "elvis.server"
    static let archivedFieldKey = "elvis.archivedField"
    static let fieldsKey = "elvis.fieldDefinitions"
    static let fieldsInfoKey = "elvis.fieldDefinitionsInfo"

    static var server: String {
        get { return (UserDefaults.standard.string(forKey: serverKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: serverKey) }
    }
    static var archivedField: String {
        get { return UserDefaults.standard.string(forKey: archivedFieldKey) ?? "" }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: archivedFieldKey)
            ElvisCatalog.shared.archivedField = newValue
        }
    }
    static var fieldsInfo: String { return UserDefaults.standard.string(forKey: fieldsInfoKey) ?? "" }

    /// The user name typed last (memory only, to fill the next login in).
    private static var lastUser = ""

    static func setup() {
        ElvisClient.appVersion = App.version
        DispatchQueue.main.async { RestoreDownloads.shared.load() }     // alpha.150: restores being watched, from before
        ElvisCatalog.shared.archivedField = archivedField
        ElvisCatalog.shared.fields = ElvisFields.decode(UserDefaults.standard.data(forKey: fieldsKey))
        VirtualPlaces.shared.add(source)
        // alpha.167 (user): an expanded Elvis folder in the list loads its next 200 when its last row comes into view
        FileListController.virtualPageLoader = { obj, done in
            guard let pg = obj as? ElvisPager, let next = pg.next, !pg.busy else { done(nil, false); return }
            pg.busy = true
            queue.async {
                let r = ElvisCatalog.shared.nextPage(next)
                DispatchQueue.main.async {
                    pg.busy = false
                    if let e = r.error {
                        if e.kind == .notLoggedIn { sessionLost() }
                        App.log.warn("Elvis: more of an open folder could not be read (\(e.kind))")
                        done(nil, false)
                        return
                    }
                    pg.next = r.next
                    pg.total = r.total
                    done(r.entries, r.next != nil)
                }
            }
        }
        let n = ElvisCatalog.shared.fields.count
        App.log.info("Elvis: server \(server.isEmpty ? "not set" : "set"), \(n) field definitions, archived flag \(archivedField.isEmpty ? "not set" : "set")")
    }

    static var sidebarTooltip: String {
        if let c = ElvisCatalog.shared.client, c.isLoggedIn {
            return "Elvis (read-only): logged in as \(c.userName ?? "?") on \(c.host)"
        }
        return server.isEmpty ? "Elvis (read-only): set the server in Settings > Elvis" : "Elvis (read-only): click to log in"
    }

    // MARK: Field definitions

    /// Read and check a field-definitions file (HTML page or JSON) off the main thread, then keep it.
    static func importFields(from path: String, done: @escaping (String?) -> Void) {
        queue.async {
            let data = FileManager.default.contents(atPath: path)
            let list = data.flatMap { ElvisFields.parse($0) }
            DispatchQueue.main.async {
                guard let l = list, let enc = ElvisFields.encode(l) else {
                    done("This file doesn't look like Elvis's field definitions (no field table with assetPath, filename and folderPath was found). Use the admin page saved as HTML, or the JSON made from it.")
                    return
                }
                let f = DateFormatter()
                f.dateFormat = "yyyy-MM-dd HH:mm"
                let withFF = l.filter { $0.fileFields }.count
                UserDefaults.standard.set(enc, forKey: fieldsKey)
                UserDefaults.standard.set("\(l.count) fields (\(withFF) written into files by Elvis), imported \(f.string(from: Date()))", forKey: fieldsInfoKey)
                ElvisCatalog.shared.fields = l
                App.log.info("Elvis: \(l.count) field definitions imported (\(withFF) with fileFields)")
                done(nil)
            }
        }
    }

    // MARK: Logging in (main thread)

    private static var waiting: [(Bool) -> Void] = []
    private static var prompting = false

    /// Calls `done(true)` once logged in (asking for the login if needed), `done(false)` if the user cancelled
    /// or something is missing. Several panes asking at once get one login.
    static func whenLoggedIn(_ done: @escaping (Bool) -> Void) {
        if ElvisCatalog.shared.client?.isLoggedIn == true { done(true); return }
        waiting.append(done)
        if prompting { return }
        prompting = true
        DispatchQueue.main.async { ask(message: nil) }
    }

    private static func finish(_ ok: Bool) {
        prompting = false
        let w = waiting
        waiting = []
        for f in w { f(ok) }
        NotificationCenter.default.post(name: Elvis.statusChanged, object: nil)
    }

    static let statusChanged = Notification.Name("PhotoLabElvisStatusChanged")

    private static func ask(message: String?) {
        let srv = server
        if srv.isEmpty {
            if alert("No Elvis server is set", "Type its address in Settings > Elvis (for example http://elvis.example.org).", settingsButton: true) {
                (NSApp.delegate as? AppDelegate)?.openElvisSettings(nil)
            }
            finish(false)
            return
        }
        if ElvisCatalog.shared.fields.isEmpty {
            if alert("Field definitions are missing", "Import them before using Elvis: Settings > Elvis > Import Field Definitions. PhotoLab needs them to know which Elvis fields are written into the files themselves.", settingsButton: true) {
                (NSApp.delegate as? AppDelegate)?.openElvisSettings(nil)
            }
            finish(false)
            return
        }
        let client: ElvisClient
        do { client = try ElvisClient(server: srv) } catch {
            _ = alert("Can't use this Elvis server", "\(error)", settingsButton: false)
            finish(false)
            return
        }
        guard let login = ElvisLoginPanel.ask(server: client.server, user: lastUser, message: message) else {
            finish(false)
            return
        }
        lastUser = login.user
        queue.async {
            var failure: String? = nil
            do { try client.login(user: login.user, password: login.password) } catch { failure = "\(error)" }
            DispatchQueue.main.async {
                if let f = failure {
                    App.log.warn("W-ELVIS-3 login refused or failed")
                    ask(message: f)
                    return
                }
                ElvisCatalog.shared.client?.forget()
                ElvisPictures.forget()
                ElvisCatalog.shared.client = client
                finish(true)
            }
        }
    }

    /// Log out (Settings > Elvis, or the server changed).
    static func logout() {
        guard let c = ElvisCatalog.shared.client else { return }
        ElvisCatalog.shared.client = nil
        ElvisPictures.forget()
        queue.async { c.logout() }
        NotificationCenter.default.post(name: Elvis.statusChanged, object: nil)
        reloadPanes()
    }

    /// The session ended and logging in again failed: forget the client, so the next visit asks.
    static func sessionLost() {
        if let c = ElvisCatalog.shared.client, !c.isLoggedIn {
            ElvisCatalog.shared.client = nil
            NotificationCenter.default.post(name: Elvis.statusChanged, object: nil)
        }
    }

    static func reloadPanes() {
        for w in NSApp.windows {
            guard let c = w.windowController as? BrowserWindowController else { continue }
            for p in c.panes {
                for t in p.tabs { t.keptElvis = nil }      // alpha.154: something changed in Elvis: tabs ask again
                if ElvisCatalog.isElvis(p.currentPath) { p.list.reload(showHidden: false) }
            }
        }
    }

    /// true = the user chose "Open Settings".
    @discardableResult
    static func alert(_ title: String, _ text: String, settingsButton: Bool) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: settingsButton ? "Open Settings" : "OK")
        if settingsButton { a.addButton(withTitle: "Cancel") }
        return a.runModal() == .alertFirstButtonReturn && settingsButton
    }
}

/// The list's source for Elvis folders: read on Elvis's queue, answered on the main thread. alpha.136: the
/// first 200 items, in the list's order; the rest as the list or Contact Sheet scrolls (ElvisPager).
final class ElvisFolders: VirtualFolderSource {
    /// alpha.154: the asking pane's filters (set by its list just before it asks).
    static var requestFilter = ""
    static var requestCollections = true

    func handles(_ path: String) -> Bool { return ElvisCatalog.isElvis(path) }

    func list(_ path: String, completion: @escaping ([FileEntry], String) -> Void) {
        let sort = FileListController.virtualRequestSort
        let filter = ElvisFolders.requestFilter, cols = ElvisFolders.requestCollections
        Elvis.whenLoggedIn { ok in
            guard ok else { completion([], "Not logged in to Elvis (click Elvis in the sidebar to log in)"); return }
            Elvis.queue.async {
                let r = ElvisCatalog.shared.listing(path, sort: sort, filter: filter, collections: cols)
                DispatchQueue.main.async {
                    if r.error?.kind == .notLoggedIn { Elvis.sessionLost() }
                    let folders = r.entries.filter { $0.kind == .directory && ElvisCatalog.shared.ref($0.path)?.kind == .folder }.count
                    let collection = ElvisCatalog.shared.ref(path)?.kind == .collection
                    FileListController.virtualHandOver = r.next.map {
                        ElvisPager(next: $0, total: r.total, what: collection ? "items in this collection" : "items",
                                   prefix: collection ? "" : "\(folders) folder\(folders == 1 ? "" : "s"), ")
                    }
                    completion(r.entries, r.status)
                    FileListController.virtualHandOver = nil
                    DispatchQueue.main.async { Elvis.checkAllPanes() }
                }
            }
        }
    }

    func displayPath(_ path: String) -> String {
        return ElvisCatalog.isElvis(path) ? ElvisCatalog.shared.displayPath(path) : path
    }
}

/// alpha.136: what an Elvis list (folder, collection, search, Include subfolders) loads next, 200 at a time.
final class ElvisPager {
    var next: ElvisCatalog.Next?
    var total: Int
    var busy = false
    let what: String
    let prefix: String
    /// Search and Include subfolders: the pane's search ticket they belong to (nil: a folder listing).
    var ticket: String?

    init(next: ElvisCatalog.Next, total: Int, what: String, prefix: String = "") {
        self.next = next
        self.total = total
        self.what = what
        self.prefix = prefix
    }

    var status: String {
        return prefix + ElvisCatalog.loadedStatus(next?.start ?? total, total, next, what: what)
    }
}

extension Elvis {
    /// Panes watched for scrolling (once each).
    private static var watched = Set<ObjectIdentifier>()

    /// alpha.138: a pane's Elvis hooks - its order (Elvis sorts, PhotoLab never does), the two Sort menus,
    /// and loading more as it scrolls.
    static func setUpPane(_ pane: BrowserPane) {
        pane.list.serverSortProvider = { [weak pane] in pane?.elvisServerSort ?? "filename" }
        pane.list.onServerSortChanged = { [weak pane] in
            guard let p = pane else { return }
            p.setElvisSort(p.list.sortForServer)
        }
        pane.photoBar.onElvisSort = { [weak pane] s in pane?.setElvisSort(s) }
        pane.search.onElvisSort = { [weak pane] s in pane?.setElvisSort(s) }
        pane.list.beforeVirtualRequest = { [weak pane] in
            ElvisFolders.requestFilter = pane?.elvisFilterQuery ?? ""
            ElvisFolders.requestCollections = pane?.elvisFilter.showsCollections ?? true
        }
        pane.photoBar.onElvisFilter = { [weak pane] f in pane?.setElvisFilter(f) }
        pane.photoBar.onElvisClear = { [weak pane] in pane?.clearElvisFilter() }
        watchScrolling(pane)
    }

    /// Load more when the list or the Contact Sheet of `pane` scrolls near the end of what is loaded.
    static func watchScrolling(_ pane: BrowserPane) {
        let id = ObjectIdentifier(pane)
        if watched.contains(id) { return }
        watched.insert(id)
        for sv in [pane.list.scroll, pane.gridScroll] as [NSScrollView] {
            let clip = sv.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                NotificationCenter.default.addObserver(forName: name, object: clip, queue: .main) { [weak pane] _ in
                    if let p = pane { checkMore(p); p.list.checkNodePaging() }
                }
            }
        }
    }

    static func checkAllPanes() {
        for w in NSApp.windows {
            guard let c = w.windowController as? BrowserWindowController else { continue }
            for p in c.panes where p.list.virtualPaging is ElvisPager { checkMore(p) }
        }
    }

    /// alpha.138 (user: the scroll bar must never reach the bottom while there is more): the next page is
    /// asked for three screens before the end, and pages follow one another while that is still so.
    static let prefetchScreens: CGFloat = 3

    /// Near the end of a shown, paged Elvis list: ask for the next page.
    static func checkMore(_ pane: BrowserPane) {
        guard let pg = pane.list.virtualPaging as? ElvisPager, !pg.busy, pg.next != nil else { return }
        // alpha.167 (user): the list (a tree) pages its top level when its last top-level row is near the view, not by
        // the scroll bar - expanded folders above it must not hold it back. The contact sheet stays as it is.
        if !pane.list.scroll.isHidden && pane.list.scroll.window != nil {
            if pane.list.lastTopRowNear { loadMore(pane, pg) }
            return
        }
        for sv in [pane.gridScroll] as [NSScrollView] where !sv.isHidden && sv.window != nil {
            guard let doc = sv.documentView else { continue }
            let clip = sv.contentView.bounds
            let remaining = doc.isFlipped ? doc.frame.height - clip.maxY : clip.minY
            if remaining < clip.height * prefetchScreens { loadMore(pane, pg); return }
        }
    }

    private static func loadMore(_ pane: BrowserPane, _ pg: ElvisPager) {
        guard let n = pg.next else { return }
        pg.busy = true
        queue.async {
            let r = ElvisCatalog.shared.nextPage(n)
            DispatchQueue.main.async { [weak pane] in
                pg.busy = false
                guard let p = pane, p.list.virtualPaging === pg else { return }    // the view moved on
                if let e = r.error {
                    if e.kind == .notLoggedIn { sessionLost() }
                    show(p, pg, "Elvis didn't send more: \(e.message)")
                    return
                }
                pg.next = r.next
                pg.total = r.total
                p.list.appendResults(r.entries)
                p.refreshGrid()
                show(p, pg, pg.status)
                DispatchQueue.main.async { checkMore(p) }
            }
        }
    }

    private static func show(_ p: BrowserPane, _ pg: ElvisPager, _ text: String) {
        if pg.ticket == nil { p.list.setVirtualStatus(text) } else { p.searchStatus = text }
        p.updateStatus()
    }
}

// MARK: - The login

enum ElvisLoginPanel {
    /// Asks for user name and password (nothing is kept on disk). nil = cancelled.
    static func ask(server: String, user: String, message: String?) -> (user: String, password: String)? {
        let a = NSAlert()
        a.messageText = "Log in to Elvis"
        var info = "Server: \(server)\nYour login is kept in memory only, until PhotoLab quits or you log out (Settings > Elvis)."
        if let m = message, !m.isEmpty { info = m + "\n\n" + info }
        a.informativeText = info
        a.addButton(withTitle: "Log In")
        a.addButton(withTitle: "Cancel")
        let userField = NSTextField(string: user)
        userField.placeholderString = "User name"
        let pwField = NSSecureTextField(string: "")
        pwField.placeholderString = "Password"
        for f in [userField, pwField] as [NSTextField] { f.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        let stack = NSStackView(views: [userField, pwField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 56)
        a.accessoryView = stack
        a.window.initialFirstResponder = user.isEmpty ? userField : pwField
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let u = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.isEmpty || pwField.stringValue.isEmpty { return ask(server: server, user: u, message: "Type both the user name and the password.") }
        return (u, pwField.stringValue)
    }
}

// MARK: - The pane side

extension BrowserPane {
    @objc func goElvis(_ sender: Any?) { navigate(to: ElvisCatalog.root) }

    /// alpha.138: the Elvis Metadata window (follows the selection of the pane in front).
    @objc func showElvisMetadata(_ sender: Any?) { ElvisTools.open("metadata", for: self) }
    /// alpha.139: Metadata > Elvis Tools - show or hide the panel.
    @objc func toggleElvisTools(_ sender: Any?) { ElvisTools.toggle(for: self) }

    /// The search field in Elvis: Elvis's own query language; inside a folder everything below it, inside a
    /// collection its members. alpha.136: Elvis's own search bar (the term and a way back), 200 at a time.
    func startElvisSearch(_ q: SearchQuery, everywhere: Bool = false) {
        // alpha.149: Sherlock searches all of Elvis (and so does a new order on its results); the search bar this folder
        let all = everywhere
        BrowserPane.searchesEverywhere[ObjectIdentifier(self)] = all
        let text = q.text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty && q.extensions.isEmpty {
            showMessage("Nothing to search for", "Type Elvis search words, for example: smith  or  filename:DSC_0001*  or  rating:5")
            return
        }
        stopSearch()
        saveTabState()
        search.setElvisSort(elvisSort)
        search.showElvis(text)
        elvisLastSearch = q
        runElvisQuery(text, extensions: q.extensions, scope: all ? ElvisCatalog.root : currentPath, what: all ? "found by Sherlock" : "found in Elvis",
                      title: all ? "Sherlock" : "Search: \(text)")
    }

    static var searchesEverywhere = [ObjectIdentifier: Bool]()

    // MARK: Elvis's own right-click menu, Reveal in New Tab, Sherlock (alpha.149, user)

    /// In Elvis the file-system commands don't apply: its own menu.
    func elvisContextMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = []) {
            let i = m.addItem(withTitle: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = self
        }
        let assets = list.selectedRowEntries().filter { ElvisCatalog.shared.ref($0.path)?.kind == .asset }
        if list.selectedRowEntries().isEmpty {
            add("New Folder", #selector(newFolder(_:)))
            add("New Elvis Collection\u{2026}", #selector(newElvisCollection(_:)))
            m.addItem(NSMenuItem.separator())
            add("Refresh", #selector(refresh(_:)))
            add("Compare Folders (with the other pane)", #selector(compareFolders(_:)))     // alpha.155
            return m
        }
        if !assets.isEmpty {
            add("Reveal in New Tab", #selector(revealInNewTab(_:)), "F", [.shift])
            add("Sherlock (every version of it)", #selector(sherlock(_:)))
            m.addItem(NSMenuItem.separator())
            add("Download from Elvis\u{2026}", #selector(downloadFromElvis(_:)))
            add("Metadata", #selector(showElvisMetadata(_:)), "i", [])
            add("Print\u{2026}", #selector(printPictures(_:)))
            // alpha.172: marks kept in PhotoLab only, from Elvis's preview - nothing is written to Elvis
            m.addItem(withTitle: "Teach Goodbye Drill", action: nil, keyEquivalent: "").submenu = teachDrillMenu()
            m.addItem(NSMenuItem.separator())
        }
        add("Copy Name", #selector(copyElvisNames(_:)))
        add("Copy Elvis Path", #selector(copyElvisPaths(_:)))
        return m
    }

    /// Shift-F: each selected asset shown in its folder, in a new tab, selected (a search result or a Subfolders
    /// view seen where it lives). Up to 10 folders.
    @objc func revealInNewTab(_ sender: Any?) {
        let assets = list.selectedRowEntries().filter { ElvisCatalog.isElvis($0.path) && ElvisCatalog.shared.ref($0.path)?.kind == .asset }
        guard !assets.isEmpty else { NSSound.beep(); return }
        var byFolder: [(String, [String])] = []
        for e in assets {
            let dir = Paths.parent(e.path)
            if let i = byFolder.firstIndex(where: { $0.0 == dir }) { byFolder[i].1.append(e.name) } else { byFolder.append((dir, [e.name])) }
        }
        for (dir, names) in byFolder.prefix(10) {
            newTab(path: dir)
            navigate(to: dir, select: names, addHistory: false)
        }
        App.log.info("Elvis: revealed \(assets.count) asset(s) in \(min(10, byFolder.count)) new tab(s)")
    }

    /// Sherlock (the Elvis Browser's): every asset that shares a document id with the selected one (its versions,
    /// layouts that place it, retouches made from it), its base name, its collections or its capture time - a
    /// search of all of Elvis, its question shown in the search bar.
    @objc func sherlock(_ sender: Any?) {
        guard let e = list.selectedRowEntries().first(where: { ElvisCatalog.shared.ref($0.path)?.kind == .asset }) else { NSSound.beep(); return }
        let cat = ElvisCatalog.shared
        Elvis.queue.async { [weak self] in
            let r = cat.record(e.path)
            DispatchQueue.main.async {
                guard let s = self else { return }
                guard let md = r.metadata, let q = ElvisCatalog.sherlockQuery(md) else {
                    s.showMessage("Sherlock has nothing to look for", r.error ?? "Elvis gave \(e.name) no document ids, base name, collections or capture time.")
                    return
                }
                App.log.info("Elvis: Sherlock for one asset (\(q.count) characters)")
                var sq = SearchQuery()
                sq.text = q
                // alpha.154 (user): Sherlock's results in a new tab (the folder stays as it was in this one)
                s.newTab(path: s.currentPath)
                s.startElvisSearch(sq, everywhere: true)
            }
        }
    }

    @objc func copyElvisNames(_ sender: Any?) {
        let names = list.selectedRowEntries().map { $0.name }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
    }

    @objc func copyElvisPaths(_ sender: Any?) {
        let paths = list.selectedRowEntries().map { ElvisCatalog.elvisPath($0.path) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    // MARK: Elvis's order (alpha.138)

    private static var sorts = [ObjectIdentifier: String]()
    private static var lastSearches = [ObjectIdentifier: SearchQuery]()

    /// This pane's Elvis order for the Contact Sheet, searches and Include subfolders: Imported, newest
    /// first, until another is picked.
    var elvisSort: String {
        get { return BrowserPane.sorts[ObjectIdentifier(self)] ?? ElvisCatalog.defaultSort }
        set { BrowserPane.sorts[ObjectIdentifier(self)] = newValue }
    }

    var elvisLastSearch: SearchQuery? {
        get { return BrowserPane.lastSearches[ObjectIdentifier(self)] }
        set { BrowserPane.lastSearches[ObjectIdentifier(self)] = newValue }
    }

    /// The order to ask Elvis for a folder or collection: the Contact Sheet's; in the list, the list's
    /// column (by name: alphabetical).
    var elvisServerSort: String {
        return viewMode == "photo" ? elvisSort : list.sortForServer
    }

    /// A Sort menu (Contact Sheet, Elvis search bar, a list header in results) picked another order: Elvis
    /// is asked again from the start.
    func setElvisSort(_ s: String) {
        elvisSort = s
        photoBar.setElvisSort(s)
        search.setElvisSort(s)
        askElvisAgain()
    }

    // MARK: The Elvis bar's filters (alpha.154, user: the Elvis Browser's top bar)

    private static var filters = [ObjectIdentifier: ElvisFilter]()

    /// This pane's filters (No Vault starts as it was last left, on any pane).
    var elvisFilter: ElvisFilter {
        get {
            if let f = BrowserPane.filters[ObjectIdentifier(self)] { return f }
            var f = ElvisFilter()
            f.noVault = UserDefaults.standard.bool(forKey: "elvis.noVault")
            return f
        }
        set { BrowserPane.filters[ObjectIdentifier(self)] = newValue }
    }

    var elvisFilterQuery: String { return elvisFilter.query(vault: Elvis.vaultFolder) }

    func setElvisFilter(_ f: ElvisFilter) {
        elvisFilter = f
        UserDefaults.standard.set(f.noVault, forKey: "elvis.noVault")
        photoBar.setElvisFilter(f)
        App.log.info("Elvis filters: kind \(f.kind), stars \(f.stars)\(f.exactStars ? "=" : "+"), no vault \(f.noVault)")
        askElvisAgain()
    }

    /// Clear (as the Elvis Browser's): all assets, any stars (No Vault stays); a search goes back to its folder.
    func clearElvisFilter() {
        var f = elvisFilter
        f.kind = 0
        f.stars = 0
        f.exactStars = false
        elvisFilter = f
        photoBar.setElvisFilter(f)
        if list.resultsMode && !list.virtualFolder && recursiveRoot == nil {
            endSearchUI(reload: true)
            updateTitle()
        } else {
            askElvisAgain()
        }
    }

    /// The order or the filters changed: Elvis is asked again from the start, for what the pane shows.
    func askElvisAgain() {
        guard ElvisCatalog.isElvis(currentPath) else { return }
        if recursiveRoot != nil {
            startElvisSubfolders()
        } else if list.resultsMode && !list.virtualFolder, let q = elvisLastSearch {
            startElvisSearch(q, everywhere: BrowserPane.searchesEverywhere[ObjectIdentifier(self)] ?? false)
        } else {
            list.reload(showHidden: Prefs.showHidden)
        }
    }

    /// Between List and Contact Sheet: a folder is asked again when the two orders differ.
    func elvisViewModeChanged() {
        guard ElvisCatalog.isElvis(currentPath), list.virtualFolder, !list.loading else { return }
        if list.virtualServerSort != elvisServerSort { list.reload(showHidden: Prefs.showHidden) }
    }

    /// alpha.136 Include subfolders in Elvis: one query for everything below the folder (Elvis's
    /// ancestorPaths), 200 at a time - never a walk through the folders.
    func startElvisSubfolders() {
        let root = currentPath
        endSearchUI(reload: false)
        recursiveToken += 1
        recursiveRoot = root
        runElvisQuery("", extensions: [], scope: root, what: "items in this folder and its subfolders", title: nil)
    }

    private func runElvisQuery(_ text: String, extensions exts: [String], scope: String, what: String, title: String?) {
        lastSummary = nil
        recursiveToken += 1
        if title != nil { recursiveRoot = nil }
        list.showMatchColumn = false
        list.beginResults()
        search.running = true
        if let t = title { window?.title = t }
        searchStatus = "Asking Elvis\u{2026}"
        overlay.isHidden = true
        updateStatus()
        refreshGrid()
        App.log.info("Elvis query started (\(text.isEmpty ? "subfolders" : "\(text.count) characters"), scope \(scope == ElvisCatalog.root ? "all" : "a folder or collection"))")
        let ticket = UUID().uuidString
        archiveSearchTicket = ticket
        // alpha.138: Imported (newest first) unless another order was picked; relevance only for a search
        var sort = elvisSort
        if text.isEmpty && sort == "relevance" { sort = ElvisCatalog.defaultSort }
        let filter = elvisFilterQuery
        Elvis.whenLoggedIn { [weak self] ok in
            guard ok else {
                guard let s = self, s.archiveSearchTicket == ticket else { return }
                s.list.endResults()
                s.search.running = false
                s.searchStatus = "Not logged in to Elvis"
                s.updateStatus()
                return
            }
            Elvis.queue.async {
                let r = ElvisCatalog.shared.search(text, extensions: exts, scope: scope, sort: sort, filter: filter)
                DispatchQueue.main.async {
                    if r.error?.kind == .notLoggedIn { Elvis.sessionLost() }
                    guard let s = self, s.archiveSearchTicket == ticket, s.list.resultsMode else { return }
                    s.list.appendResults(r.entries)
                    s.list.endResults()
                    s.search.running = false
                    if let n = r.next {
                        let pg = ElvisPager(next: n, total: r.total, what: what)
                        pg.ticket = ticket
                        s.list.virtualPaging = pg
                        s.searchStatus = pg.status
                    } else {
                        s.searchStatus = r.error == nil ? ElvisCatalog.loadedStatus(r.total, r.total, nil, what: what) : r.status
                    }
                    s.refreshGrid()
                    s.updateStatus()
                    App.log.info("Elvis query: \(r.entries.count) shown of \(r.total)")
                    DispatchQueue.main.async { Elvis.checkMore(s) }
                }
            }
        }
    }
}

// MARK: - Elvis's Sort menu (Contact Sheet bar and Elvis search bar)

enum ElvisSortMenu {
    /// A pull-down: its title says the order; then the orders, then the direction.
    static func fill(_ menu: NSPopUpButton, current: String, relevance: Bool, target: AnyObject, pick: Selector) {
        let cur = ElvisCatalog.splitSort(current)
        menu.removeAllItems()
        menu.addItem(withTitle: "Sort: " + ElvisCatalog.sortTitle(current))
        func add(_ title: String, _ tag: String, _ on: Bool) {
            menu.addItem(withTitle: title)
            menu.lastItem?.representedObject = tag
            menu.lastItem?.state = on ? .on : .off
            menu.lastItem?.target = target
            menu.lastItem?.action = pick
        }
        if relevance { add("Relevance (searches)", "relevance", cur.field == "relevance") }
        for c in ElvisCatalog.sortChoices { add(c.title, "f:" + c.field, c.field == cur.field) }
        menu.menu?.addItem(NSMenuItem.separator())
        add("Newest / largest / Z first (descending)", "d:1", cur.field != "relevance" && cur.descending)
        add("Oldest / smallest / A first (ascending)", "d:0", cur.field != "relevance" && !cur.descending)
        menu.sizeToFit()
    }

    /// The order an item stands for, from the `current` one (nil: no change).
    static func picked(_ item: NSMenuItem, current: String) -> String? {
        guard let r = item.representedObject as? String else { return nil }
        let cur = ElvisCatalog.splitSort(current)
        if r == "relevance" { return "relevance" }
        if r.hasPrefix("f:") {
            let f = String(r.dropFirst(2))
            let desc = cur.field == "relevance" ? (f != "filename") : cur.descending
            return f + (desc ? "-desc" : "-asc")
        }
        if r.hasPrefix("d:") {
            let f = cur.field == "relevance" ? "assetCreated" : cur.field
            return f + (r == "d:1" ? "-desc" : "-asc")
        }
        return nil
    }
}

// MARK: - Settings > Elvis

final class ElvisSettingsController: NSObject, NSTextFieldDelegate {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 740))
    private let serverField = NSTextField(string: "")
    private let archivedField = NSTextField(string: "")
    private let vaultField = NSTextField(string: "")       // alpha.154: what No Vault leaves out
    /// alpha.150: restores from tape (the lab's archive service)
    private let ltoCheck = NSButton(checkboxWithTitle: "LTO interaction: restores from tape, through the archive service at:", target: nil, action: nil)
    private let serviceField = NSTextField(string: "")
    /// alpha.171 (user): uploads keep the last upload's pace
    private let paceCheck = NSButton(checkboxWithTitle: "Keep the upload speed: each new upload starts with the last upload\u{2019}s pause and speed limit", target: nil, action: nil)
    private let tapesField = NSTextField(string: "")       // alpha.151: the tape library (its queue)
    private let fieldsStatus = NSTextField(wrappingLabelWithString: "")
    private let sessionStatus = NSTextField(wrappingLabelWithString: "")
    private let logoutButton = NSButton(title: "Log Out", target: nil, action: nil)
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        func note(_ s: String) -> NSTextField {
            let t = NSTextField(wrappingLabelWithString: s)
            t.font = NSFont.systemFont(ofSize: 11)
            t.textColor = NSColor.secondaryLabelColor
            t.widthAnchor.constraint(equalToConstant: 540).isActive = true
            return t
        }
        let intro = NSTextField(wrappingLabelWithString: "Elvis appears in the sidebar under Archives and in Go > Elvis: browse, search, preview, download, upload, new folders and collections. Nothing in Elvis is ever moved, renamed or deleted from PhotoLab, and nothing is ever fetched back from tape unless you ask for a restore.")
        intro.widthAnchor.constraint(equalToConstant: 540).isActive = true

        let serverLabel = NSTextField(labelWithString: "Elvis server:")
        serverField.placeholderString = "http://elvis.example.org"
        serverField.target = self
        serverField.action = #selector(serverChanged(_:))
        serverField.delegate = self
        serverField.cell?.sendsActionOnEndEditing = true
        serverField.widthAnchor.constraint(equalToConstant: 360).isActive = true

        let fieldsLabel = NSTextField(labelWithString: "Field definitions:")
        let importButton = NSButton(title: "Import Field Definitions\u{2026}", target: self, action: #selector(importFields(_:)))
        fieldsStatus.widthAnchor.constraint(equalToConstant: 540).isActive = true
        let fieldsNote = note("Elvis shows them only on its admin page. Save that page as HTML (or use the JSON made from it) and import it here. Needed before logging in. They stay on this Mac and travel with Export PhotoLab Data.")

        let archLabel = NSTextField(labelWithString: "Field that marks archived (truncated) assets:")
        archivedField.placeholderString = "field name"
        archivedField.target = self
        archivedField.action = #selector(archivedChanged(_:))
        archivedField.delegate = self
        archivedField.cell?.sendsActionOnEndEditing = true
        archivedField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let archNote = note("An asset whose field holds \u{201C}true\u{201D} shows a tape badge (\u{1F4FC} Archived). Leave empty for no badges.")
        let vaultLabel = NSTextField(labelWithString: "Vault folder (left out by No Vault on the Contact Sheet bar):")
        vaultField.placeholderString = "/Vault"
        vaultField.target = self
        vaultField.action = #selector(vaultChanged(_:))
        vaultField.delegate = self
        vaultField.cell?.sendsActionOnEndEditing = true
        vaultField.widthAnchor.constraint(equalToConstant: 320).isActive = true

        ltoCheck.target = self
        ltoCheck.action = #selector(ltoChanged(_:))
        paceCheck.target = self
        paceCheck.action = #selector(paceChanged(_:))
        let paceNote = note("The pause between files and the speed limit are set with an upload\u{2019}s gear button. Off: every upload starts with no limit.")
        serviceField.placeholderString = "http://server:port"
        serviceField.target = self
        serviceField.action = #selector(ltoChanged(_:))
        serviceField.delegate = self
        serviceField.cell?.sendsActionOnEndEditing = true
        serviceField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        tapesField.placeholderString = "tape library: https://server"
        tapesField.target = self
        tapesField.action = #selector(ltoChanged(_:))
        tapesField.delegate = self
        tapesField.cell?.sendsActionOnEndEditing = true
        tapesField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let ltoNote = note("Off: no restores and no requests to the archive service or the tape library (for a Mac away from the lab network). The tape library's own certificate is accepted for its address only, and only while this is on. When either can't be reached, PhotoLab says so and carries on.")
        let sessionLabel = NSTextField(labelWithString: "Session:")
        sessionStatus.widthAnchor.constraint(equalToConstant: 540).isActive = true
        logoutButton.target = self
        logoutButton.action = #selector(logout(_:))
        let sessionNote = note("The login is kept in memory only. When Elvis ends the session, PhotoLab logs in again by itself and repeats what it was doing.")

        let stack = NSStackView(views: [intro, serverLabel, serverField, fieldsLabel, fieldsStatus, importButton, fieldsNote,
                                        archLabel, archivedField, archNote, vaultLabel, vaultField, paceCheck, paceNote, ltoCheck, serviceField, tapesField, ltoNote, sessionLabel, sessionStatus, logoutButton, sessionNote])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for v in [intro, serverField, fieldsNote, archNote, vaultField, paceNote, ltoNote] { stack.setCustomSpacing(18, after: v) }
        stack.setCustomSpacing(4, after: paceCheck)
        for v in [serverLabel, fieldsLabel, archLabel, sessionLabel] { stack.setCustomSpacing(4, after: v) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -24),
        ])
        observer = NotificationCenter.default.addObserver(forName: Elvis.statusChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    func refresh() {
        serverField.stringValue = Elvis.server
        archivedField.stringValue = Elvis.archivedField
        vaultField.stringValue = Elvis.vaultFolder
        ltoCheck.state = Elvis.ltoEnabled ? .on : .off
        paceCheck.state = Elvis.keepUploadPace ? .on : .off
        serviceField.stringValue = Elvis.archiveServiceAddress
        serviceField.isEnabled = Elvis.ltoEnabled
        tapesField.stringValue = Elvis.tapeLibraryAddress
        tapesField.isEnabled = Elvis.ltoEnabled
        let info = Elvis.fieldsInfo
        fieldsStatus.stringValue = ElvisCatalog.shared.fields.isEmpty ? "Not imported - PhotoLab won't log in to Elvis without them."
            : (info.isEmpty ? "\(ElvisCatalog.shared.fields.count) fields" : info)
        if let c = ElvisCatalog.shared.client, c.isLoggedIn {
            sessionStatus.stringValue = "Logged in as \(c.userName ?? "?") on \(c.server)\(c.serverVersion.map { " (Elvis \($0))" } ?? "")."
            logoutButton.isEnabled = true
        } else {
            sessionStatus.stringValue = "Not logged in."
            logoutButton.isEnabled = false
        }
    }

    @objc private func serverChanged(_ sender: Any?) {
        let v = serverField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if v == Elvis.server { return }
        Elvis.server = v
        Elvis.logout()            // a new server needs a new login
        App.log.info("Elvis: server address changed")
        refresh()
    }

    @objc private func archivedChanged(_ sender: Any?) {
        let v = archivedField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if v == Elvis.archivedField { return }
        Elvis.archivedField = v
        App.log.info("Elvis: archived flag field \(v.isEmpty ? "cleared" : "set")")
        Elvis.reloadPanes()
    }

    @objc private func vaultChanged(_ sender: Any?) {
        let v = vaultField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if v == Elvis.vaultFolder { return }
        if !v.isEmpty && !v.hasPrefix("/") {
            NSSound.beep()
            fieldsStatus.stringValue = "The vault folder is an Elvis path: it starts with /."
            return
        }
        Elvis.vaultFolder = v
        App.log.info("Elvis: vault folder \(v.isEmpty ? "cleared" : "set")")
        Elvis.reloadPanes()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === vaultField { vaultChanged(nil) }
        if (obj.object as? NSTextField) === serverField { serverChanged(nil) }
        if (obj.object as? NSTextField) === archivedField { archivedChanged(nil) }
        if (obj.object as? NSTextField) === serviceField || (obj.object as? NSTextField) === tapesField { ltoChanged(nil) }
    }

    @objc private func paceChanged(_ sender: Any?) {
        Elvis.keepUploadPace = paceCheck.state == .on
        Log.shared?.info("Settings: Elvis uploads keep the last pace: \(Elvis.keepUploadPace ? "on" : "off")")
    }

    /// alpha.150: LTO interaction and the archive service's address.
    @objc private func ltoChanged(_ sender: Any?) {
        Elvis.ltoEnabled = ltoCheck.state == .on
        let a = serviceField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty && ArchiveService(base: a) == nil {
            NSSound.beep()
            fieldsStatus.stringValue = "The archive service address must be http://server:port (or https)."
        } else {
            Elvis.archiveServiceAddress = a
        }
        let t = tapesField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty && TapeQueue.url(t) == nil {
            NSSound.beep()
            fieldsStatus.stringValue = "The tape library address must be https://server."
        } else {
            Elvis.tapeLibraryAddress = t
        }
        serviceField.isEnabled = Elvis.ltoEnabled
        tapesField.isEnabled = Elvis.ltoEnabled
        App.log.info("LTO interaction \(Elvis.ltoEnabled ? "on" : "off")\(Elvis.archiveServiceAddress.isEmpty ? ", no archive service address" : "")")
    }

    @objc private func importFields(_ sender: Any?) {
        let picked = FolderChooser.chooseFiles(title: "Import Elvis Field Definitions", prompt: "Import",
                                               message: "Choose Elvis's field definitions: the admin page saved as HTML, or the JSON made from it.",
                                               types: ["html", "htm", "json"])
        guard let p = picked.first else { return }
        fieldsStatus.stringValue = "Reading\u{2026}"
        Elvis.importFields(from: p) { [weak self] err in
            if let e = err { Elvis.alert("Field definitions not imported", e, settingsButton: false) }
            self?.refresh()
        }
    }

    @objc private func logout(_ sender: Any?) {
        Elvis.logout()
        refresh()
    }
}

// MARK: - An Elvis tab put back as it was left (alpha.154, user)

/// What an Elvis tab showed when it was left: a folder or collection, its Subfolders view, or a search
/// (Sherlock too) - the items loaded so far, what loads next, the selection and the scroll position.
final class KeptElvis {
    enum Kind { case folder, subfolders, search }
    let kind: Kind
    let path: String
    let mode: String
    let entries: [FileEntry]
    let pager: ElvisPager?
    let status: String
    let serverSort: String
    let query: SearchQuery?
    let everywhere: Bool
    let title: String?
    let selection: [String]
    let y: CGFloat
    let width: CGFloat
    /// the pane's order and filters then (changed since: Elvis is asked again)
    let sort: String
    let filter: String

    init(kind: Kind, path: String, mode: String, entries: [FileEntry], pager: ElvisPager?, status: String, serverSort: String,
         query: SearchQuery?, everywhere: Bool, title: String?, selection: [String], y: CGFloat, width: CGFloat, sort: String, filter: String) {
        self.kind = kind; self.path = path; self.mode = mode; self.entries = entries; self.pager = pager; self.status = status
        self.serverSort = serverSort; self.query = query; self.everywhere = everywhere; self.title = title; self.selection = selection
        self.y = y; self.width = width; self.sort = sort; self.filter = filter
    }
}

extension BrowserPane {
    /// The Elvis view shown now, to keep with its tab (nil: not Elvis, or still loading).
    func keepElvisView() -> KeptElvis? {
        guard ElvisCatalog.isElvis(currentPath), ftpBrowser == nil, !list.loading, active < tabs.count else { return nil }
        let kind: KeptElvis.Kind
        var q: SearchQuery? = nil
        if list.virtualFolder {
            kind = .folder
        } else if list.resultsMode, let r = recursiveRoot, r == currentPath {
            kind = .subfolders
        } else if list.resultsMode, let s = elvisLastSearch {
            kind = .search
            q = s
        } else {
            return nil
        }
        let clip = viewMode == "list" ? list.scroll.contentView : gridScroll.contentView
        return KeptElvis(kind: kind, path: currentPath, mode: viewMode, entries: list.topEntries, pager: list.virtualPaging as? ElvisPager,
                         status: kind == .folder ? list.virtualStatus : searchStatus, serverSort: list.virtualServerSort, query: q,
                         everywhere: BrowserPane.searchesEverywhere[ObjectIdentifier(self)] ?? false, title: window?.title,
                         selection: list.selectedPaths(), y: clip.bounds.origin.y, width: clip.bounds.width, sort: elvisSort, filter: elvisFilterQuery)
    }

    /// Put a kept Elvis view back (false: it no longer fits - another view, order, filter or Subfolders setting -
    /// and the tab is read as usual). Same pane size: the same scroll position; resized meanwhile: the
    /// selection's first item is brought into view.
    func restoreElvisView(_ k: KeptElvis) -> Bool {
        guard active < tabs.count, k.path == tabs[active].path, k.mode == viewMode, ftpBrowser == nil,
              k.sort == elvisSort, k.filter == elvisFilterQuery else { return false }
        let deep = subfoldersOn && viewMode == "photo"
        if k.kind == .subfolders && !deep { return false }
        if k.kind == .folder && deep { return false }
        let photo = viewMode != "list"
        let clip = photo ? gridScroll.contentView : list.scroll.contentView
        let sameSize = abs(clip.bounds.width - k.width) < 1
        if recursiveRoot != nil { stopRecursive(reload: false) }     // the other tab's
        k.pager?.busy = false
        list.pendingScrollY = nil
        pendingScroll = nil
        if photo {
            gridShownPath = ""
            pendingScroll = (k.path, sameSize ? k.y : 0)                 // 0: the first selected item into view
        }
        switch k.kind {
        case .folder:
            list.showVirtualKept(k.path, entries: k.entries, status: k.status, paging: k.pager, serverSort: k.serverSort, select: k.selection)
        case .subfolders, .search:
            recursiveToken += 1
            lastSummary = nil
            if k.kind == .subfolders {
                recursiveRoot = k.path
            } else {
                BrowserPane.searchesEverywhere[ObjectIdentifier(self)] = k.everywhere
                elvisLastSearch = k.query
                search.setElvisSort(elvisSort)
                search.showElvis(k.query?.text ?? "")
            }
            list.showMatchColumn = false
            list.beginResults(at: k.path)
            list.appendResults(k.entries)
            list.endResults()
            search.running = false
            let ticket = UUID().uuidString
            archiveSearchTicket = ticket
            if let pg = k.pager { pg.ticket = ticket; list.virtualPaging = pg }
            searchStatus = k.status
            overlay.isHidden = true
            list.select(paths: k.selection, scroll: false)
        }
        refreshGrid()
        if !photo {
            if sameSize { list.setScrollY(k.y) } else { list.select(paths: k.selection, scroll: true) }
        }
        updateStatus()
        App.log.info("Elvis tab put back as it was left (\(k.entries.count) items, \(sameSize ? "same place" : "resized: selection into view"))")
        DispatchQueue.main.async { [weak self] in if let s = self { Elvis.checkMore(s) } }
        return true
    }
}
