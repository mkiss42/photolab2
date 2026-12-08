// FaceTools.swift  (PhotoLab P22, PLAN.md section 8)
// The face tool's folder tools, each in its own window (not attached to the Faces window):
//   Auto Tag       - names found go into Persons Shown (added, never replacing), through PhotoLab's
//                    checked metadata writer; the face database or a Persons Shown folder of named
//                    faces ("Ann_Example_01.png", or one folder per person) as the reference.
//   Sort by Person - the face tool's FTP Sorter: each picture copied into <folder>_presorted/<Name>/
//                    (NNKs for unknown faces), with its RAW / JPEG / sidecar.
//   FaceGrabber    - head-and-shoulders crops of every face into <folder>_faces/<Name>/
//                    (z_NNK for unknown ones), at full size.
//   Find a Person  - the pictures a person is in (the face tool's search_for_name). alpha.95 (user): a
//                    click on one shows it selected in the PhotoLab window already showing its folder,
//                    else in a new window; dragged onto a window, that window goes there (as a Comm path);
//                    Add to Metadata puts the person's name into Persons Shown and Keywords of the
//                    pictures selected in the list (through the checked writer; names already there kept).
// The folder: typed, dropped (also from a PhotoLab pane) or chosen; it starts as the front pane's
// folder. Sub-folders are included; a RAW+JPEG pair is read once (the JPEG). Stop ends after the
// picture being read. Nothing is replaced: copies and crops go to new names, metadata through the writer.

import AppKit

final class FaceToolWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum Kind: String { case autoTag, sorter, grabber, findPerson }

    private static var open: [Kind: FaceToolWindow] = [:]

    static func show(_ k: Kind, folder: String?) {
        let w = open[k] ?? FaceToolWindow(k)
        open[k] = w
        if let f = folder, !w.running, w.folderField.stringValue.isEmpty || !w.touched { w.folderField.stringValue = f }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    let kind: Kind
    private var running = false
    private var touched = false
    private let stopFlag = AtomicInt()

    // Views
    private let folderField = FaceDropField()
    private let refFace = NSButton(radioButtonWithTitle: "Use Face Database", target: nil, action: nil)
    private let refFolder = NSButton(radioButtonWithTitle: "Use Persons Shown folder", target: nil, action: nil)
    private let refField = FaceDropField()
    private let nameField = NSTextField()
    private var nameCompletion: NameCompletion?
    private let withSet = NSButton(checkboxWithTitle: "With its RAW, JPEG and sidecar", target: nil, action: nil)
    private let goButton = NSButton(title: "Go!", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let imageView = MarkedImageView()
    private let facesTable = NSTableView()
    private var faces: [IdentifiedFace] = []
    private let info = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let results = NSTableView()
    private var found: [String] = []            // Find a Person's pictures; the others' problems
    /// alpha.95: Find a Person - each found picture's set (RAW, JPEG; no sidecars), the folder and the person of
    /// the last run.
    private var foundSets: [[String]] = []
    private var foundRoot = ""
    private var foundPerson = ""
    private let addButton = NSButton(title: "Add to Metadata", target: nil, action: nil)
    private var adding = false
    private var title: String {
        switch kind {
        case .autoTag: return "Auto Face Tag"
        case .sorter: return "Sort by Person (FTP Sorter)"
        case .grabber: return "FaceGrabber"
        case .findPerson: return "Find a Person"
        }
    }

    init(_ k: Kind) {
        kind = k
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 520), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 620, height: 420)
        super.init(window: w)
        w.title = title
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabFaceTool-" + k.rawValue) { w.center() }
        w.setFrameAutosaveName("PhotoLabFaceTool-" + k.rawValue)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func row(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.spacing = spacing
        r.alignment = .centerY
        return r
    }

    private func build() {
        guard let c = window?.contentView else { return }
        let head = NSTextField(labelWithString: title)
        head.font = NSFont.boldSystemFont(ofSize: 17)
        head.alignment = .center
        let sep = NSBox()
        sep.boxType = .separator

        folderField.placeholderString = kind == .autoTag ? "The folder to tag (drop it here)" : "The folder (drop it here)"
        folderField.onChange = { [weak self] in self?.touched = true }
        let choose = NSButton(title: "Open\u{2026}", target: self, action: #selector(chooseFolder(_:)))
        choose.bezelStyle = .rounded
        folderField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var rows: [NSView] = [row([folderField, choose])]

        switch kind {
        case .autoTag:
            refFace.target = self; refFace.action = #selector(refChanged(_:))
            refFolder.target = self; refFolder.action = #selector(refChanged(_:))
            refFace.state = .on
            refField.placeholderString = "Drop the Persons Shown folder here"
            refField.isEnabled = false
            refField.setContentHuggingPriority(.defaultLow, for: .horizontal)
            refField.toolTip = "Named faces: files such as Ann_Example_01.png (the name is the file name without the numbers), or one folder per person (the folder's name)."
            rows.append(row([refFace, refFolder, refField]))
        case .sorter:
            withSet.state = .on
            withSet.toolTip = "Each picture is copied with the other files of the same name next to it (RAW, JPEG, .xmp)."
            rows.append(row([withSet, NSView()]))
        case .findPerson:
            nameField.placeholderString = "Who (type part of a name: the face database's names show up)"
            nameCompletion = NameCompletion(nameField)
            nameCompletion?.onReturn = { [weak self] in self?.go(nil) }
            nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)
            rows.append(row([NSTextField(labelWithString: "Person:"), nameField]))
        case .grabber:
            break
        }
        goButton.target = self; goButton.action = #selector(go(_:)); goButton.bezelStyle = .rounded
        stopButton.target = self; stopButton.action = #selector(stop(_:)); stopButton.bezelStyle = .rounded
        stopButton.isEnabled = false
        goButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        if kind == .findPerson {
            addButton.target = self; addButton.action = #selector(addToMetadata(_:)); addButton.bezelStyle = .rounded
            addButton.isEnabled = false
            addButton.toolTip = "Puts the person's name into Persons Shown and Keywords of the pictures selected in the list (names already there are kept)."
            rows.append(row([goButton, stopButton, addButton]))
        } else {
            rows.append(row([goButton, stopButton]))
        }

        // Middle: the picture being read, its faces; for Find a Person also the pictures found.
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.resizingMask = .autoresizingMask
        facesTable.addTableColumn(col)
        facesTable.headerView = nil
        facesTable.rowHeight = 34
        facesTable.usesAlternatingRowBackgroundColors = true
        facesTable.dataSource = self
        facesTable.delegate = self
        let facesScroll = NSScrollView()
        facesScroll.documentView = facesTable
        facesScroll.hasVerticalScroller = true
        facesScroll.borderType = .bezelBorder
        let rcol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("r"))
        rcol.resizingMask = .autoresizingMask
        results.addTableColumn(rcol)
        results.headerView = nil
        results.usesAlternatingRowBackgroundColors = true
        results.dataSource = self
        results.delegate = self
        results.target = self
        if kind == .findPerson {
            // alpha.95: click = show it; drag onto a window = that window goes there; several can be selected.
            results.action = #selector(clickResult(_:))
            results.allowsMultipleSelection = true
            results.setDraggingSourceOperationMask(.generic, forLocal: true)
            results.setDraggingSourceOperationMask([], forLocal: false)
        } else {
            results.doubleAction = #selector(revealResult(_:))
        }
        let resScroll = NSScrollView()
        resScroll.documentView = results
        resScroll.hasVerticalScroller = true
        resScroll.borderType = .bezelBorder
        resScroll.toolTip = kind == .findPerson ? "Click a picture to show it in PhotoLab (in the window showing its folder, else a new one), or drag it onto a window. Select several and press Add to Metadata to name the person in them." : "Pictures that could not be read or written."

        info.lineBreakMode = .byTruncatingMiddle
        info.textColor = NSColor.secondaryLabelColor
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.style = .bar

        let top = NSStackView(views: [head, sep] + rows)
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 6
        for v in [sep] + rows { v.leadingAnchor.constraint(equalTo: top.leadingAnchor).isActive = true; v.trailingAnchor.constraint(equalTo: top.trailingAnchor).isActive = true }
        head.leadingAnchor.constraint(equalTo: top.leadingAnchor).isActive = true
        head.trailingAnchor.constraint(equalTo: top.trailingAnchor).isActive = true

        for v in [top, imageView, facesScroll, resScroll, info, progress] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: c.topAnchor, constant: 8),
            top.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8), top.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            imageView.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            imageView.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8),
            imageView.widthAnchor.constraint(equalTo: c.widthAnchor, multiplier: 0.55, constant: -12),
            facesScroll.topAnchor.constraint(equalTo: imageView.topAnchor),
            facesScroll.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 8),
            facesScroll.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            facesScroll.heightAnchor.constraint(equalTo: imageView.heightAnchor, multiplier: 0.45),
            resScroll.topAnchor.constraint(equalTo: facesScroll.bottomAnchor, constant: 6),
            resScroll.leadingAnchor.constraint(equalTo: facesScroll.leadingAnchor),
            resScroll.trailingAnchor.constraint(equalTo: facesScroll.trailingAnchor),
            resScroll.bottomAnchor.constraint(equalTo: imageView.bottomAnchor),
            info.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 6),
            info.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8), info.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            progress.topAnchor.constraint(equalTo: info.bottomAnchor, constant: 4),
            progress.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8), progress.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            progress.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -8),
        ])
        imageView.onClick = { [weak self] in
            guard let s = self, let im = s.imageView.image else { return }
            LargeFacePicture.show(im, faces: s.faces, title: s.title)
        }
        info.stringValue = intro
    }

    private var intro: String {
        switch kind {
        case .autoTag: return "Names found are added to Persons Shown (nothing already there is removed)."
        case .sorter: return "Copies go to a new folder next to this one: <folder>_presorted/<Name>/ (NNKs: faces not known)."
        case .grabber: return "Face crops go to a new folder next to this one: <folder>_faces/<Name>/ (z_NNK: faces not known)."
        case .findPerson: return "The pictures with this person are listed here as they are found."
        }
    }

    // MARK: Controls

    @objc private func chooseFolder(_ sender: Any?) {
        guard let win = window else { return }
        _ = win
        FolderChooser.begin(FolderChooser.folderOptions("Choose a Folder", start: folderField.stringValue)) { r in
            if let path = r.first { self.folderField.stringValue = path; self.touched = true }
        }
    }

    @objc private func refChanged(_ sender: Any?) {
        refField.isEnabled = refFolder.state == .on
    }

    @objc private func stop(_ sender: Any?) {
        stopFlag.value = 1
        goButton.title = "Stopping\u{2026}"
        stopButton.isEnabled = false
    }

    func windowWillClose(_ notification: Notification) {
        if running { stopFlag.value = 1 }
        FaceToolWindow.open[kind] = nil
    }

    // MARK: Results tables

    func numberOfRows(in tableView: NSTableView) -> Int { return tableView === facesTable ? faces.count : found.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === results {
            let tf = NSTextField(labelWithString: found[row])
            tf.lineBreakMode = .byTruncatingMiddle
            return tf
        }
        let f = faces[row]
        let cell = NSTableCellView()
        let iv = NSImageView()
        if let c = f.crop { iv.image = NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height)) }
        let tf = NSTextField(labelWithString: f.label ?? "Unknown")
        tf.textColor = f.label == nil ? NSColor.secondaryLabelColor : NSColor.labelColor
        for v in [iv, tf] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 30), iv.heightAnchor.constraint(equalToConstant: 30),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6), tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            tf.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
        ])
        if let e = f.face.eyes { cell.toolTip = String(format: "eyes %@ (%.3f)", e.rawValue, min(f.face.eyeLeft, f.face.eyeRight)) }
        return cell
    }

    @objc private func revealResult(_ sender: Any?) {
        let r = results.clickedRow
        guard kind == .findPerson, r >= 0, r < found.count else { return }
        FaceToolWindow.reveal(foundPath(r))
    }

    private func foundPath(_ r: Int) -> String { return Paths.join(foundRoot, found[r]) }

    /// alpha.95: a single click (no Shift / Cmd: those pick several for Add to Metadata).
    @objc private func clickResult(_ sender: Any?) {
        let r = results.clickedRow
        guard kind == .findPerson, r >= 0, r < found.count else { return }
        let mods = NSApp.currentEvent?.modifierFlags.intersection([.shift, .command]) ?? []
        if !mods.isEmpty { return }
        FaceToolWindow.reveal(foundPath(r))
    }

    /// alpha.95 (user): selected in a visible PhotoLab window that lists it already (that window comes forward,
    /// this one keeps the keys); otherwise a new window on its folder with it selected. Nothing is read.
    static func reveal(_ path: String) {
        for w in NSApp.orderedWindows where w.isVisible && !w.isMiniaturized {
            guard let c = w.windowController as? BrowserWindowController else { continue }
            for pane in c.panes where path.hasPrefix(pane.currentPath + "/") && pane.list.lists(path: path) {
                pane.list.select(paths: [path], scroll: true)
                pane.grid.setSelection(paths: [path])
                w.orderFront(nil)
                App.log.info("FACES find a person: shown in an open window")
                return
            }
        }
        App.log.info("FACES find a person: shown in a new window")
        PhotoLabReveal.show(path)
    }

    // alpha.95: a found picture dragged out - as a Comm path, so a PhotoLab pane goes there (nothing is copied
    // or moved; other apps get nothing).
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard tableView === results, kind == .findPerson, row >= 0, row < found.count else { return nil }
        let item = NSPasteboardItem()
        item.setPropertyList(["path": foundPath(row), "dir": false], forType: CommDrag.type)
        return item
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard kind == .findPerson, (notification.object as? NSTableView) === results else { return }
        addButton.isEnabled = !adding && !results.selectedRowIndexes.isEmpty && !foundPerson.isEmpty
    }

    /// alpha.95 (user): the person's name into Persons Shown and Keywords of the selected pictures (each with its
    /// RAW / JPEG; sidecars through the writer). Values are read fresh first; a picture that has both already
    /// is not written at all.
    @objc private func addToMetadata(_ sender: Any?) {
        let rows = results.selectedRowIndexes.filter { $0 < foundSets.count }
        let name = foundPerson
        guard !rows.isEmpty, !name.isEmpty, !adding else { NSSound.beep(); return }
        let sets = rows.map { foundSets[$0] }
        adding = true
        addButton.isEnabled = false
        info.stringValue = "Adding \(name) to \(sets.count) picture\(sets.count == 1 ? "" : "s")\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async {
            var work: [(image: String, change: MetaChange)] = []
            var already = 0
            for set in sets {
                guard let primary = set.first(where: { !PhotoFormats.isRaw(Paths.lastComponent($0)) }) ?? set.first else { continue }
                let file = MetaPlan.currentFile(for: primary).file
                let rec = App.ops.readMetadataValues([file])[file] ?? [:]
                let persons = MetaPlan.listValues(MetaPlan.current(.personsShown, in: rec))
                let keywords = MetaPlan.listValues(MetaPlan.current(.keywords, in: rec))
                var c = MetaChange()
                let newPersons = FaceWalk.appendPersons(persons, [name])
                if newPersons.count > persons.count { c.set[.personsShown] = newPersons.joined(separator: ", ") }
                if !keywords.contains(where: { $0.lowercased() == name.lowercased() }) { c.addKeywords = [name] }
                if c.isEmpty { already += 1; continue }
                for p in set { work.append((image: p, change: c)) }
            }
            let r = work.isEmpty ? nil : FilesWritten.writeGroups(work)
            let failed = r?.failed.count ?? 0
            App.log.info("FACES find a person: name added to \(sets.count - already) picture set(s), \(already) had it, \(failed) not written")
            DispatchQueue.main.async {
                self.adding = false
                self.addButton.isEnabled = !self.results.selectedRowIndexes.isEmpty
                var t = "\(name) added to \(sets.count - already) picture\(sets.count - already == 1 ? "" : "s")"
                if already > 0 { t += "; \(already) had the name already" }
                if failed > 0 { t += "; \(failed) file\(failed == 1 ? "" : "s") could not be written (nothing lost)" }
                self.info.stringValue = t + "."
            }
        }
    }

    // MARK: The run

    private func say(_ t: String) { DispatchQueue.main.async { self.info.stringValue = t } }

    @objc private func go(_ sender: Any?) {
        guard !running else { return }
        let root = folderField.stringValue.trimmingCharacters(in: .whitespaces)
        var isDir: ObjCBool = false
        guard !root.isEmpty, FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            FaceWindow.alert("Choose a folder first", "Type it, drop it on the field, or press Open.")
            return
        }
        if VirtualPlaces.isVirtual(root) { FaceWindow.alert("That place isn\u{2019}t on a drive", "The tools work on folders on a drive or share (not Archives or Elvis)."); return }
        var only: Set<String>? = nil
        var person = ""
        if kind == .findPerson {
            person = nameField.stringValue.trimmingCharacters(in: .whitespaces)
            guard let p = Faces.shared.db.person(named: person) else {
                FaceWindow.alert("\"\(person)\" is not in the face database", "Type the name as the Database Manager shows it.")
                return
            }
            only = [p.id]
            person = p.name
        }
        let useRef = kind == .autoTag && refFolder.state == .on
        let ref = refField.stringValue.trimmingCharacters(in: .whitespaces)
        if useRef && !Sys.exists(ref) { FaceWindow.alert("Choose the Persons Shown folder", "Drop it on the field next to \"Use Persons Shown folder\"."); return }
        let copySet = withSet.state == .on
        running = true
        stopFlag.value = 0
        goButton.title = "Working\u{2026}"
        stopButton.isEnabled = true
        found = []
        foundSets = []
        foundRoot = root
        foundPerson = person
        addButton.isEnabled = false
        results.reloadData()
        progress.doubleValue = 0
        let kind = self.kind
        DispatchQueue.global(qos: .userInitiated).async {
            let msg = self.run(kind, root: root, only: only, person: person, refFolder: useRef ? ref : nil, copySet: copySet)
            DispatchQueue.main.async {
                self.running = false
                self.addButton.isEnabled = !self.adding && !self.results.selectedRowIndexes.isEmpty && !self.foundPerson.isEmpty
                self.goButton.title = "Go!"
                self.stopButton.isEnabled = false
                self.info.stringValue = msg
                self.progress.doubleValue = self.progress.maxValue
            }
        }
    }

    /// Off the main thread. Returns the closing line.
    private func run(_ kind: Kind, root: String, only: Set<String>?, person: String, refFolder: String?, copySet: Bool) -> String {
        let stop = { self.stopFlag.value != 0 }
        let rootName = Paths.lastComponent(root)
        let outDir = kind == .sorter ? Paths.join(Paths.parent(root), rootName + "_presorted")
                                     : Paths.join(Paths.parent(root), rootName + "_faces")
        say("Looking for pictures\u{2026}")
        let groups = FaceWalk.groups(root, skip: { p in p == outDir || p.hasSuffix("_presorted") || p.hasSuffix("_faces") },
                                     isRaw: { PhotoFormats.isRaw($0) }, isImage: { PhotoFormats.isImage($0) },
                                     isSidecar: { PhotoFormats.isSidecar($0) }, stop: stop)
        if stop() { return "Stopped." }
        guard !groups.isEmpty else { return "No pictures in that folder." }

        // Auto Tag with a Persons Shown folder: a face database of its own, in memory only.
        var refDB: FaceDB? = nil
        if let rf = refFolder {
            say("Reading the Persons Shown folder\u{2026}")
            let r = FaceDB(path: "", origin: "persons-shown", files: nil)
            var n = 0, bad: [String] = []
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: rf))?.filter { !$0.hasPrefix(".") }.sorted() ?? []
            var refs: [(String, String)] = []          // (picture, name)
            for e in entries {
                let p = Paths.join(rf, e)
                var d: ObjCBool = false
                guard FileManager.default.fileExists(atPath: p, isDirectory: &d) else { continue }
                if d.boolValue {
                    for f in ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []).sorted() where PhotoFormats.isImage(f) && !f.hasPrefix(".") {
                        refs.append((Paths.join(p, f), e))
                    }
                } else if PhotoFormats.isImage(e) {
                    refs.append((p, FaceWalk.nameFromFile(e)))
                }
            }
            for (p, name) in refs where !name.isEmpty {
                if stop() { return "Stopped." }
                let res = Faces.shared.analyze(FaceWorkItem(id: 0, path: p, screen: false), db: r)
                if res.engineMissing { return res.error ?? "The face engine could not start." }
                // The biggest face in a reference picture is the person.
                if let f = res.faces.max(by: { ($0.face.box[2] - $0.face.box[0]) < ($1.face.box[2] - $1.face.box[0]) }) {
                    r.addFace(person: name, vector: f.face.vector, source: Paths.lastComponent(p), box: f.face.box, score: f.face.score)
                    n += 1
                } else {
                    bad.append(Paths.lastComponent(p))
                }
            }
            App.log.info("FACES auto tag: \(n) reference faces, \(bad.count) pictures without a face")
            if n == 0 { return "No faces found in the Persons Shown folder." }
            refDB = r
        }

        var done = 0, tagged = 0, copied = 0, grabs = 0, problems = 0
        let total = groups.count
        DispatchQueue.main.async { self.progress.maxValue = Double(total) }
        for (i, g) in groups.enumerated() {
            if stop() { break }
            let rel = String(g.primary.dropFirst(root.count).drop { $0 == "/" })
            say("[\(i + 1) of \(total)] \(rel)")
            let res = Faces.shared.analyze(FaceWorkItem(id: 0, path: g.primary, screen: false), db: refDB, only: only, keepFull: kind == .grabber)
            if res.engineMissing { return res.error ?? "The face engine could not start." }
            let pic = res.picture
            DispatchQueue.main.async {
                self.imageView.image = pic
                self.imageView.faces = res.faces
                self.faces = res.faces
                self.facesTable.reloadData()
                self.progress.doubleValue = Double(i + 1)
            }
            if let e = res.error { problem(rel + ": " + e); problems += 1; continue }
            let names = res.faces.compactMap { $0.label }
            switch kind {
            case .findPerson:
                if !names.isEmpty {
                    let set = g.members.filter { PhotoFormats.isImage(Paths.lastComponent($0)) && !PhotoFormats.isSidecar(Paths.lastComponent($0)) }
                    DispatchQueue.main.async { self.found.append(rel); self.foundSets.append(set.isEmpty ? [g.primary] : set); self.results.reloadData() }
                    App.log.info("FACES find a person: found in a picture")
                }
            case .autoTag:
                guard !names.isEmpty else { break }
                let pics = g.members.filter { PhotoFormats.isImage(Paths.lastComponent($0)) && !PhotoFormats.isSidecar(Paths.lastComponent($0)) }
                let cur = App.ops.readMetadataValues([g.primary])[g.primary].map { MetaPlan.current(.personsShown, in: $0) } ?? ""
                let old = MetaPlan.listValues(cur)
                let new = FaceWalk.appendPersons(old, names.sorted())
                guard new.count > old.count else { break }
                var c = MetaChange()
                c.set[.personsShown] = new.joined(separator: ", ")
                let r = FilesWritten.writeGroups(pics.map { (image: $0, change: c) })
                if r.failed.isEmpty { tagged += 1 } else { problems += 1; for f in r.failed { problem("\(Paths.lastComponent(f.path)): \(f.error.description)") } }
            case .sorter:
                guard !res.faces.isEmpty else { break }
                let files = copySet ? g.members : [g.primary]
                for dest in Set(res.faces.map { $0.label.map(FaceToolWindow.safe) ?? "NNKs" }) {
                    let dir = Paths.join(outDir, dest)
                    do {
                        try App.ops.ensureFolders(dir)
                        for f in files {
                            let target = Paths.join(dir, Paths.lastComponent(f))
                            // Already sorted there (a run again): not copied twice.
                            var e: Int32 = 0
                            if let a = Sys.lstatInfo(target, &e), let b = Sys.lstatInfo(f, &e), a.size == b.size { continue }
                            _ = try App.ops.copyVerified(f, to: target)
                            copied += 1
                        }
                    } catch {
                        problems += 1
                        problem("\(rel): not copied to \(dest) (\(error))")
                    }
                }
            case .grabber:
                guard !res.faces.isEmpty, let full = res.full, let p = pic, p.width > 0 else { break }
                let s = Double(full.width) / Double(p.width)
                _ = App.files.makeDir(App.files.tempDir)
                for (k, f) in res.faces.enumerated() {
                    let name = f.label.map(FaceToolWindow.safe) ?? "z_NNK"
                    let r = FaceGrab.rect(box: f.face.box.map { Double($0) * s }, width: full.width, height: full.height)
                    guard let crop = Faces.crop(full, r, maxSide: 0, rect: true), let png = FaceWindow.png(crop) else { problems += 1; continue }
                    let tmp = Paths.join(App.files.tempDir, "grab-\(UUID().uuidString).png")
                    defer { App.files.removeOwned(tmp) }
                    do {
                        guard App.files.writeData(png, to: tmp) else { throw FileOpError.refused("temporary file") }
                        let dir = Paths.join(outDir, name)
                        try App.ops.ensureFolders(dir)
                        _ = try App.ops.copyVerified(tmp, to: Paths.join(dir, "\(name)_\(i + 1)-\(k).png"))
                        grabs += 1
                    } catch {
                        problems += 1
                        problem("\(rel): face \(k + 1) not saved (\(error))")
                    }
                }
            }
            done += 1
        }
        let stopped = stop() ? "Stopped after \(done) of \(total) pictures" : "Done: \(total) pictures"
        App.log.info("FACES tool \(kind.rawValue): \(done) of \(total) pictures, \(problems) problems")
        switch kind {
        case .autoTag: return "\(stopped); \(tagged) tagged" + (problems > 0 ? "; \(problems) not written (listed)" : "") + "."
        case .sorter: return "\(stopped); \(copied) files copied into \(Paths.lastComponent(outDir))" + (problems > 0 ? "; \(problems) problems (listed)" : "") + "."
        case .grabber: return "\(stopped); \(grabs) faces saved in \(Paths.lastComponent(outDir))" + (problems > 0 ? "; \(problems) problems (listed)" : "") + "."
        case .findPerson: return "\(stopped); \(person) is in \(found.count)."
        }
    }

    private func problem(_ t: String) {
        DispatchQueue.main.async { if self.kind != .findPerson { self.found.append(t); self.results.reloadData() } }
    }

    /// A person's name as a folder or file name.
    static func safe(_ n: String) -> String {
        var s = n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if s.hasPrefix(".") { s = "_" + s }
        return s.isEmpty ? "NNK" : s
    }
}

/// A text field that takes a dropped folder (from Finder or a PhotoLab pane).
final class FaceDropField: NSTextField {
    var onChange: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        lineBreakMode = .byTruncatingMiddle
        (cell as? NSTextFieldCell)?.isScrollable = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private func path(_ s: NSDraggingInfo) -> String? {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.first?.path
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return isEnabled && path(sender) != nil ? .copy : [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let p = path(sender) else { return false }
        var d: ObjCBool = false
        FileManager.default.fileExists(atPath: p, isDirectory: &d)
        stringValue = d.boolValue ? p : Paths.parent(p)
        onChange?()
        return true
    }
    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        onChange?()
    }
}
