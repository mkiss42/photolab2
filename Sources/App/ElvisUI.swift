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
        ElvisCatalog.shared.archivedField = archivedField
        ElvisCatalog.shared.fields = ElvisFields.decode(UserDefaults.standard.data(forKey: fieldsKey))
        VirtualPlaces.shared.add(source)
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
            for p in c.panes where ElvisCatalog.isElvis(p.currentPath) { p.list.reload(showHidden: false) }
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
    func handles(_ path: String) -> Bool { return ElvisCatalog.isElvis(path) }

    func list(_ path: String, completion: @escaping ([FileEntry], String) -> Void) {
        let s = FileListController.virtualRequestSort
        let sort = ElvisCatalog.sortParam(s.column, ascending: s.ascending)
        Elvis.whenLoggedIn { ok in
            guard ok else { completion([], "Not logged in to Elvis (click Elvis in the sidebar to log in)"); return }
            Elvis.queue.async {
                let r = ElvisCatalog.shared.listing(path, sort: sort)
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
                    if let p = pane { checkMore(p) }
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

    /// Near the end (within one and a half screens) of a shown, paged Elvis list: ask for the next page.
    static func checkMore(_ pane: BrowserPane) {
        guard let pg = pane.list.virtualPaging as? ElvisPager, !pg.busy, pg.next != nil else { return }
        for sv in [pane.list.scroll, pane.gridScroll] as [NSScrollView] where !sv.isHidden && sv.window != nil {
            guard let doc = sv.documentView else { continue }
            let clip = sv.contentView.bounds
            let remaining = doc.isFlipped ? doc.frame.height - clip.maxY : clip.minY
            if remaining < clip.height * 1.5 { loadMore(pane, pg); return }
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

    /// The search field in Elvis: Elvis's own query language; inside a folder everything below it, inside a
    /// collection its members. alpha.136: Elvis's own search bar (the term and a way back), 200 at a time.
    func startElvisSearch(_ q: SearchQuery) {
        let text = q.text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty && q.extensions.isEmpty {
            showMessage("Nothing to search for", "Type Elvis search words, for example: smith  or  filename:DSC_0001*  or  rating:5")
            return
        }
        stopSearch()
        saveTabState()
        search.showElvis(text)
        runElvisQuery(text, extensions: q.extensions, scope: currentPath, what: "found in Elvis", title: "Search: \(text)")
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
        let order = list.sortForServer
        let sort = ElvisCatalog.sortParam(order.column, ascending: order.ascending)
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
                let r = ElvisCatalog.shared.search(text, extensions: exts, scope: scope, sort: sort)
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

// MARK: - Settings > Elvis

final class ElvisSettingsController: NSObject, NSTextFieldDelegate {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 420))
    private let serverField = NSTextField(string: "")
    private let archivedField = NSTextField(string: "")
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
        let intro = NSTextField(wrappingLabelWithString: "Elvis appears in the sidebar under Archives and in Go > Elvis. In this version it is read-only: browse folders and collections, search, see thumbnails, previews and metadata. Nothing in Elvis can be changed, moved or deleted from PhotoLab, and originals are never downloaded (so nothing is ever fetched back from tape).")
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

        let sessionLabel = NSTextField(labelWithString: "Session:")
        sessionStatus.widthAnchor.constraint(equalToConstant: 540).isActive = true
        logoutButton.target = self
        logoutButton.action = #selector(logout(_:))
        let sessionNote = note("The login is kept in memory only. When Elvis ends the session, PhotoLab logs in again by itself and repeats what it was doing.")

        let stack = NSStackView(views: [intro, serverLabel, serverField, fieldsLabel, fieldsStatus, importButton, fieldsNote,
                                        archLabel, archivedField, archNote, sessionLabel, sessionStatus, logoutButton, sessionNote])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for v in [intro, serverField, fieldsNote, archNote] { stack.setCustomSpacing(18, after: v) }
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

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === serverField { serverChanged(nil) }
        if (obj.object as? NSTextField) === archivedField { archivedChanged(nil) }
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
