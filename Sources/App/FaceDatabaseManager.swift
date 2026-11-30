// FaceDatabaseManager.swift  (PhotoLab P22, PLAN.md section 8)
// The face tool's Face Database Manager (ft_gui_2.py DataBaseManager), as it is - in its own window:
//   left   Search (several names: separated by commas), the people, the database in use
//   right  what is selected, the name field, Delete / Rename / Merge (each asks with a 3-2-1 countdown:
//          a second click while it counts does it; if nobody clicks, CANCELLED), Create a backup,
//          "<- Switch to this DB" (the database named in the field on the left).
// Merging more than 3 others asks "Is this a mistake?". Every change is a record in the face database
// (FaceDB), so it travels to the other PhotoLabs and back home like any other.

import AppKit

final class FaceDatabaseManager: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private static var current: FaceDatabaseManager?

    static func show() {
        let w = current ?? FaceDatabaseManager()
        current = w
        w.reload()
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    private var all: [FacePerson] = []
    private var shown: [FacePerson] = []
    private let search = NSSearchField()
    private let list = NSTableView()
    private let dbField = NSTextField()
    private let info = NSTextView()
    private let nameField = NSTextField()
    private var nameCompletion: NameCompletion?
    private let deleteButton = NSButton(title: "Delete", target: nil, action: nil)
    private let renameButton = NSButton(title: "Rename", target: nil, action: nil)
    private let mergeButton = NSButton(title: "Merge", target: nil, action: nil)
    private let backupButton = NSButton(title: "Create a backup", target: nil, action: nil)
    private let switchButton = NSButton(title: "<- Switch to this DB", target: nil, action: nil)
    private let split = NSSplitView()
    private var countdown: [ObjectIdentifier: Int] = [:]          // button -> 3, 2, 1 while it asks
    private var resetWork: [ObjectIdentifier: DispatchWorkItem] = [:]

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 300), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Face Database Manager"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 440, height: 280)
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabFaceDBManager") { w.center() }
        w.setFrameAutosaveName("PhotoLabFaceDBManager")
        // alpha.58: names from another Mac of the lab network show up while the window is open.
        NotificationCenter.default.addObserver(forName: .photoLabFacesChanged, object: nil, queue: .main) { [weak self] _ in
            if self?.window?.isVisible == true { self?.reload() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func separator() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        return b
    }

    private func stack(_ views: [NSView], grow: NSView?) -> NSView {
        let pane = NSView()
        var prev: NSView?
        for v in views {
            v.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(v)
            v.leadingAnchor.constraint(equalTo: pane.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: pane.trailingAnchor).isActive = true
            v.topAnchor.constraint(equalTo: prev?.bottomAnchor ?? pane.topAnchor, constant: prev == nil ? 0 : 5).isActive = true
            if v !== grow { v.setContentHuggingPriority(.required, for: .vertical) }
            prev = v
        }
        prev?.bottomAnchor.constraint(equalTo: pane.bottomAnchor).isActive = true
        grow?.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        grow?.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
        return pane
    }

    private func build() {
        guard let c = window?.contentView else { return }
        let title = NSTextField(labelWithString: "Face Database Manager")
        title.font = NSFont.boldSystemFont(ofSize: 17)
        title.alignment = .center

        // Left: search, people, the database in use.
        search.placeholderString = "Search"
        search.delegate = self
        (search.cell as? NSSearchFieldCell)?.sendsSearchStringImmediately = true
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("n"))
        col.resizingMask = .autoresizingMask
        list.addTableColumn(col)
        list.headerView = nil
        list.usesAlternatingRowBackgroundColors = true
        list.allowsMultipleSelection = true
        list.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        list.dataSource = self
        list.delegate = self
        let sc = NSScrollView()
        sc.documentView = list
        sc.hasVerticalScroller = true
        sc.borderType = .bezelBorder
        dbField.placeholderString = "Face database name (e.g. faces, road)"
        dbField.toolTip = "The face database in use. Type another name and press \"<- Switch to this DB\" to use that one (a new name makes a new, empty database). All are kept in PhotoLab's Faces folder on this Mac."
        let left = stack([search, sc, separator(), dbField], grow: sc)

        // Right: info, name, Delete / Rename / Merge, backup, switch.
        info.isEditable = false
        info.drawsBackground = false
        info.textContainerInset = NSSize(width: 2, height: 2)
        let infoScroll = NSScrollView()
        infoScroll.documentView = info
        infoScroll.hasVerticalScroller = true
        infoScroll.borderType = .bezelBorder
        info.autoresizingMask = [.width]
        info.isVerticallyResizable = true
        info.textContainer?.widthTracksTextView = true
        nameField.placeholderString = "Name"
        nameCompletion = NameCompletion(nameField)
        for (b, s) in [(deleteButton, #selector(deletePressed(_:))), (renameButton, #selector(renamePressed(_:))), (mergeButton, #selector(mergePressed(_:))),
                       (backupButton, #selector(backup(_:))), (switchButton, #selector(switchDB(_:)))] {
            b.target = self
            b.action = s
            b.bezelStyle = .rounded
        }
        let right = stack([infoScroll, separator(), nameField, separator(), deleteButton, renameButton, mergeButton, separator(),
                           backupButton, separator(), switchButton], grow: infoScroll)

        split.isVertical = true
        split.dividerStyle = .thin
        split.addSubview(left)
        split.addSubview(right)
        let sep = separator()
        for v in [title, sep, split] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: c.topAnchor, constant: 8), title.centerXAnchor.constraint(equalTo: c.centerXAnchor),
            sep.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5),
            sep.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 5), sep.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -5),
            split.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 5),
            split.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 5), split.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -5),
            split.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -5),
        ])
        // The face tool's split: two thirds the list, one third the actions.
        DispatchQueue.main.async {
            c.layoutSubtreeIfNeeded()
            self.split.setPosition((self.split.bounds.width - self.split.dividerThickness) * 2 / 3, ofDividerAt: 0)
        }
    }

    // MARK: Data

    func reload(keep: String? = nil) {
        PreviewFaces.shared.forgetAll()      // names may have changed
        dbField.stringValue = Faces.shared.databaseName
        let db = Faces.shared.db
        all = db.livePeople
        applySearch()
        if let k = keep?.lowercased(), let i = shown.firstIndex(where: { $0.name.lowercased() == k }) {
            list.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            list.scrollRowToVisible(i)
        }
        selectionChanged()
        window?.title = "Face Database Manager \u{2014} \(Faces.shared.databaseName): \(all.count) people"
    }

    /// The face tool's search: the text in a name (any case); "a, b" = names with a or b.
    private func applySearch() {
        let t = search.stringValue
        if t.isEmpty {
            shown = all
        } else {
            let words = t.contains(",") ? t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
                                        : [t.lowercased()]
            shown = all.filter { p in let n = p.name.lowercased(); return words.contains { n.contains($0) } }
        }
        list.reloadData()
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as AnyObject?) === search { applySearch(); selectionChanged() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let tf = NSTextField(labelWithString: shown[row].name)
        tf.lineBreakMode = .byTruncatingTail
        return tf
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged() }

    private var selected: [FacePerson] {
        return list.selectedRowIndexes.filter { $0 < shown.count }.map { shown[$0] }
    }

    private func setInfo(_ parts: [(String, Bool)]) {
        let a = NSMutableAttributedString()
        for (t, bold) in parts {
            a.append(NSAttributedString(string: t, attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: 12) : NSFont.systemFont(ofSize: 12),
                                                                 .foregroundColor: NSColor.labelColor]))
        }
        info.textStorage?.setAttributedString(a)
    }

    /// The face tool's items_selected.
    private func selectionChanged() {
        let s = selected
        if s.isEmpty {
            setInfo([])
            nameField.stringValue = ""
        } else if s.count == 1 {
            let n = s[0].faceCount
            setInfo([("Name: ", true), (s[0].name + "\n", false), ("Contains \(n) \(n == 1 ? "entry" : "entries")", true)])
            nameField.stringValue = s[0].name
        } else {
            setInfo([("\(s.count) names selected:\n", true), (s.map { $0.name }.joined(separator: "\n"), false)])
        }
    }

    // MARK: The countdown (the face tool's confirm)

    private func defaultTitle(_ b: NSButton) -> String {
        return b === deleteButton ? "Delete" : b === renameButton ? "Rename" : "Merge"
    }

    /// Shows a text for a second, then the button's own title again.
    private func flash(_ b: NSButton, _ text: String) {
        let k = ObjectIdentifier(b)
        countdown[k] = nil
        resetWork[k]?.cancel()
        b.title = text
        let w = DispatchWorkItem { [weak self] in
            guard let s = self else { return }
            if s.countdown[k] == nil { b.title = s.defaultTitle(b) }
        }
        resetWork[k] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    private func tick(_ b: NSButton) {
        let k = ObjectIdentifier(b)
        guard let n = countdown[k] else { return }
        if n <= 1 {
            flash(b, "CANCELLED")
            return
        }
        countdown[k] = n - 1
        b.title = "Sure? Click to confirm - \(n - 1)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.tick(b) }
    }

    /// First click: the countdown; a click while it counts: done.
    private func confirm(_ b: NSButton, _ action: () -> Void) {
        let k = ObjectIdentifier(b)
        if countdown[k] != nil {
            countdown[k] = nil
            action()
            return
        }
        resetWork[k]?.cancel()
        countdown[k] = 3
        b.title = "Sure? Click to confirm - 3"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.tick(b) }
    }

    @objc private func deletePressed(_ sender: Any?) { confirm(deleteButton) { removeName() } }
    @objc private func renamePressed(_ sender: Any?) { confirm(renameButton) { renameEntry() } }
    @objc private func mergePressed(_ sender: Any?) { confirm(mergeButton) { mergeEntries() } }

    // MARK: Actions

    private func removeName() {
        let s = selected
        guard s.count == 1 else { flash(deleteButton, s.isEmpty ? "Nothing selected!" : "Only 1 can be selected!"); return }
        Faces.shared.db.deletePerson(s[0].id)
        App.log.info("FACES manager: deleted a person")
        nameField.stringValue = ""
        flash(deleteButton, "Deleted!")
        reload()
    }

    private func renameEntry() {
        let s = selected
        guard s.count == 1 else { flash(renameButton, s.isEmpty ? "Nothing selected!" : "Only 1 can be selected!"); return }
        let new = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty else { flash(renameButton, "Error: No name given!"); return }
        let db = Faces.shared.db
        if let other = db.person(named: new), other.id != s[0].id { flash(renameButton, "Error: Name Exists!"); return }
        db.renamePerson(s[0].id, to: new)
        App.log.info("FACES manager: renamed a person")
        flash(renameButton, "Renamed!")
        if !shown.isEmpty, !new.lowercased().contains(search.stringValue.lowercased()) { search.stringValue = "" }
        reload(keep: new)
    }

    private func mergeEntries() {
        let s = selected
        guard s.count >= 2 else { flash(mergeButton, "Select 2 or more!"); return }
        let master = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !master.isEmpty else { flash(mergeButton, "Error: No name given!"); return }
        let db = Faces.shared.db
        var others = s.filter { $0.name.lowercased() != master.lowercased() }
        if others.count > 3 {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = "Is this a mistake?"
            a.informativeText = "You are trying to merge \(others.count) entries. This is quite unusual. Are you sure that this is not a mistake?"
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { flash(mergeButton, "CANCELLED"); return }
        }
        // Into the person with that name; a new name: the first selected one takes it.
        let into: String
        if let m = db.person(named: master) {
            into = m.id
        } else {
            into = others.removeFirst().id
            db.renamePerson(into, to: master)
        }
        for o in others where o.id != into { db.merge(o.id, into: into) }
        App.log.info("FACES manager: merged \(others.count + 1) people")
        flash(mergeButton, "Successfully merged!")
        if !master.lowercased().contains(search.stringValue.lowercased()) { search.stringValue = "" }
        reload(keep: master)
    }

    /// The whole database as a .plfaces file, YYYYMMDD_Face_Database_Backup.plfaces (never replacing one).
    @objc private func backup(_ sender: Any?) {
        guard let win = window else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Back Up Here"
        p.message = "Where the backup of the face database goes"
        p.beginSheetModal(for: win) { r in
            guard r == .OK, let dir = p.url?.path else { return }
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd"
            let name = "\(f.string(from: Date()))_Face_Database_Backup.plfaces"
            Faces.shared.queue.async {
                let tmp = Paths.join(App.files.tempDir, "backup-\(UUID().uuidString).plfaces")
                _ = App.files.makeDir(App.files.tempDir)
                var msg: String
                if App.files.writeText(Faces.shared.db.exportText(), to: tmp) {
                    do {
                        let final = try App.ops.copyVerified(tmp, to: Paths.join(dir, name))
                        msg = "Saved as \(Paths.lastComponent(final)) and checked."
                    } catch {
                        msg = "Not saved: \(error). Nothing was lost."
                    }
                } else {
                    msg = "Not saved: PhotoLab's temporary folder could not be written. Nothing was lost."
                }
                App.files.removeOwned(tmp)
                DispatchQueue.main.async { FaceWindow.alert("Face database backup", msg) }
            }
        }
    }

    @objc private func switchDB(_ sender: Any?) {
        let n = dbField.stringValue.trimmingCharacters(in: .whitespaces)
        guard Faces.validDatabaseName(n) else {
            FaceWindow.alert("That is not a face database name", "Use letters, digits, spaces, - and _ (for example: faces, road, Job 2026).")
            return
        }
        if !Sys.exists(Faces.databasePath(n)) {
            let a = NSAlert()
            a.messageText = "There is no face database called \"\(n)\""
            a.informativeText = "Make a new, empty one and use it? The one in use now (\(Faces.shared.databaseName)) stays as it is; switch back to it any time."
            a.addButton(withTitle: "Make and Use")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        Faces.shared.switchDatabase(n)
        search.stringValue = ""
        reload()
    }

    func windowWillClose(_ notification: Notification) {
        FaceDatabaseManager.current = nil
    }
}
