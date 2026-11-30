// FaceReview.swift  (PhotoLab P22, PLAN.md section 8)
// Faces > Review Unknown Faces (also right-click pictures): the faces nobody is named for in a job,
// grouped by person (FaceClustering), so each person is named once, not face by face. Each group
// shows its faces, how many pictures it is in, and the closest person in the face database as a
// suggestion. A face that does not belong is clicked off (dimmed); Name stores the group's faces for
// that name (the best 10 by detection score); Skip hides the group. Optionally the name also goes
// into the pictures' Persons Shown (added; through the checked writer, which skips pictures that
// already have it). The pictures are read once, off the main thread; Stop ends after the current one.

import AppKit

final class FaceReviewWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: FaceReviewWindow?

    static func show(folder: String?) {
        let w = current ?? FaceReviewWindow()
        current = w
        if let f = folder, !w.running, w.selection.isEmpty, w.folderField.stringValue.isEmpty { w.folderField.stringValue = f }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    static func show(pictures: [String]) {
        let w = current ?? FaceReviewWindow()
        current = w
        if !w.running {
            w.selection = pictures
            w.folderField.stringValue = ""
            w.folderField.placeholderString = "\(pictures.count) selected picture\(pictures.count == 1 ? "" : "s")"
        }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    final class ReviewFace {
        let path: String
        let members: [String]
        let crop: CGImage?
        let vector: [Float]
        let box: [Float]
        let score: Float
        var included = true
        init(path: String, members: [String], crop: CGImage?, vector: [Float], box: [Float], score: Float) {
            self.path = path; self.members = members; self.crop = crop; self.vector = vector; self.box = box; self.score = score
        }
    }

    final class Group {
        var faces: [ReviewFace] = []
        var suggestion: (String, Float)?
        var done: String?           // named as / "skipped"
        let field = NSTextField()
        var completion: NameCompletion?
    }

    private var running = false
    private var selection: [String] = []
    private let stopFlag = AtomicInt()
    private var faces: [ReviewFace] = []
    private var clusters: [FaceCluster] = []
    private var groups: [Group] = []
    private var shown: [Group] { return groups.filter { $0.done == nil && !$0.faces.isEmpty }.sorted { $0.faces.count > $1.faces.count } }
    private var rows: [Group] = []

    private let folderField = FaceDropField()
    private let goButton = NSButton(title: "Go!", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let tagBox = NSButton(checkboxWithTitle: "Also add the name to the pictures' Persons Shown", target: nil, action: nil)
    private let table = NSTableView()
    private let info = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private var lastReload = Date.distantPast

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Review Unknown Faces"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 700, height: 400)
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabFaceReview") { w.center() }
        w.setFrameAutosaveName("PhotoLabFaceReview")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let c = window?.contentView else { return }
        folderField.placeholderString = "The folder (drop it here), or right-click pictures > Review Unknown Faces"
        folderField.onChange = { [weak self] in self?.selection = [] }
        folderField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let open = NSButton(title: "Open\u{2026}", target: self, action: #selector(choose(_:)))
        for (b, s) in [(goButton, #selector(go(_:))), (stopButton, #selector(stop(_:)))] { b.target = self; b.action = s; b.bezelStyle = .rounded }
        open.bezelStyle = .rounded
        stopButton.isEnabled = false
        tagBox.state = UserDefaults.standard.bool(forKey: "review.tag") ? .on : .off
        let top = NSStackView(views: [folderField, open, goButton, stopButton])
        top.orientation = .horizontal
        top.spacing = 6
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("g"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 96
        table.usesAlternatingRowBackgroundColors = true
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        let sc = NSScrollView()
        sc.documentView = table
        sc.hasVerticalScroller = true
        sc.borderType = .bezelBorder
        info.textColor = NSColor.secondaryLabelColor
        info.lineBreakMode = .byTruncatingMiddle
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progress.style = .bar
        progress.isIndeterminate = false
        for v in [top, tagBox, sc, info, progress] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: c.topAnchor, constant: 8), top.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8),
            top.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            tagBox.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6), tagBox.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            sc.topAnchor.constraint(equalTo: tagBox.bottomAnchor, constant: 8), sc.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8),
            sc.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            info.topAnchor.constraint(equalTo: sc.bottomAnchor, constant: 6), info.leadingAnchor.constraint(equalTo: sc.leadingAnchor),
            info.trailingAnchor.constraint(equalTo: sc.trailingAnchor),
            progress.topAnchor.constraint(equalTo: info.bottomAnchor, constant: 4), progress.leadingAnchor.constraint(equalTo: sc.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: sc.trailingAnchor), progress.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -8),
        ])
        info.stringValue = "Each row is one person nobody has a name for yet. Click a face that does not belong to leave it out."
    }

    @objc private func choose(_ sender: Any?) {
        guard let win = window else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.beginSheetModal(for: win) { r in if r == .OK, let path = p.url?.path { self.folderField.stringValue = path; self.selection = [] } }
    }

    @objc private func stop(_ sender: Any?) {
        stopFlag.value = 1
        stopButton.isEnabled = false
    }

    func windowWillClose(_ notification: Notification) {
        if running { stopFlag.value = 1 }
        FaceReviewWindow.current = nil
    }

    // MARK: The run

    @objc private func go(_ sender: Any?) {
        guard !running else { return }
        let root = folderField.stringValue.trimmingCharacters(in: .whitespaces)
        let pics = selection
        if pics.isEmpty {
            var d: ObjCBool = false
            guard !root.isEmpty, FileManager.default.fileExists(atPath: root, isDirectory: &d), d.boolValue, !ArchiveCatalog.isArchive(root) else {
                FaceWindow.alert("Choose a folder first", "Type it, drop it on the field, or press Open. Or right-click pictures > Review Unknown Faces.")
                return
            }
        }
        running = true
        stopFlag.value = 0
        goButton.isEnabled = false
        stopButton.isEnabled = true
        faces = []
        clusters = []
        groups = []
        rows = []
        table.reloadData()
        DispatchQueue.global(qos: .userInitiated).async {
            let msg = self.run(root: root, pictures: pics)
            DispatchQueue.main.async {
                self.running = false
                self.goButton.isEnabled = true
                self.stopButton.isEnabled = false
                self.info.stringValue = msg
                self.reloadRows(force: true)
            }
        }
    }

    private func say(_ t: String) { DispatchQueue.main.async { self.info.stringValue = t } }

    private func run(root: String, pictures: [String]) -> String {
        let stop = { self.stopFlag.value != 0 }
        let known = { (n: String) in PhotoFormats.isImage(n) || PhotoFormats.isSidecar(n) }
        let groupsToRead: [FaceGroup]
        if !pictures.isEmpty {
            groupsToRead = FacePictures.choose(pictures, isRaw: { PhotoFormats.isRaw(Paths.lastComponent($0)) }).map { p in
                let dir = Paths.parent(p), base = FaceWalk.baseName(Paths.lastComponent(p), known: known).lowercased()
                let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                let m = names.filter { !$0.hasPrefix(".") && known($0) && FaceWalk.baseName($0, known: known).lowercased() == base }.map { Paths.join(dir, $0) }
                return FaceGroup(primary: p, members: m.isEmpty ? [p] : m)
            }
        } else {
            say("Looking for pictures\u{2026}")
            groupsToRead = FaceWalk.groups(root, skip: { $0.hasSuffix("_faces") || $0.hasSuffix("_presorted") }, isRaw: { PhotoFormats.isRaw($0) },
                                           isImage: { PhotoFormats.isImage($0) }, isSidecar: { PhotoFormats.isSidecar($0) }, stop: stop)
        }
        guard !groupsToRead.isEmpty else { return "No pictures there." }
        DispatchQueue.main.async { self.progress.maxValue = Double(groupsToRead.count) }
        var unknown = 0, knownN = 0, read = 0
        for (i, g) in groupsToRead.enumerated() {
            if stop() { break }
            say("[\(i + 1) of \(groupsToRead.count)] \(Paths.lastComponent(g.primary))")
            let res = Faces.shared.analyze(FaceWorkItem(id: 0, path: g.primary, screen: false))
            if res.engineMissing { return res.error ?? "The face engine could not start." }
            read += 1
            let pics = g.members.filter { PhotoFormats.isImage(Paths.lastComponent($0)) && !PhotoFormats.isSidecar(Paths.lastComponent($0)) }
            let pw = Float(res.picture?.width ?? 1)
            var new: [ReviewFace] = []
            for f in res.faces {
                if f.label != nil { knownN += 1; continue }
                // Too small or too unsure to be worth naming (people far behind, blurry patterns).
                let w = f.face.box[2] - f.face.box[0]
                guard f.face.score >= 0.6, w >= 40 || w / pw >= 0.03 else { continue }
                new.append(ReviewFace(path: g.primary, members: pics, crop: f.crop, vector: f.face.vector, box: f.face.box, score: f.face.score))
            }
            unknown += new.count
            DispatchQueue.main.async {
                for rf in new {
                    let idx = self.faces.count
                    self.faces.append(rf)
                    let ci = FaceClustering.add(rf.vector, index: idx, to: &self.clusters)
                    while self.groups.count <= ci { self.groups.append(Group()) }
                    self.groups[ci].faces.append(rf)
                }
                self.progress.doubleValue = Double(i + 1)
                self.reloadRows(force: false)
            }
        }
        App.log.info("FACES review: \(read) pictures, \(unknown) unknown faces, \(knownN) known")
        return (stop() ? "Stopped. " : "Done. ") + "\(read) pictures: \(unknown) faces nobody is named for yet (\(knownN) known)."
    }

    /// The rows again (at most twice a second while reading; names being typed are kept: one field per group).
    private func reloadRows(force: Bool) {
        if !force && Date().timeIntervalSince(lastReload) < 0.5 { return }
        lastReload = Date()
        // The closest known person for each group (its centre), as a suggestion.
        let db = Faces.shared.db
        for (i, g) in groups.enumerated() where g.done == nil && i < clusters.count {
            let m = db.match(clusters[i].centre)
            if let p = m.person { g.suggestion = (p.name, m.distance) }
        }
        rows = shown
        table.reloadData()
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { return rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let g = rows[row]
        let cell = NSView()
        let strip = NSStackView()
        strip.orientation = .horizontal
        strip.spacing = 3
        let best = g.faces.sorted { $0.score > $1.score }
        for f in best.prefix(10) {
            let b = NSButton(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
            b.isBordered = false
            b.imageScaling = .scaleProportionallyUpOrDown
            if let c = f.crop { b.image = NSImage(cgImage: c, size: NSSize(width: 64, height: 64)) }
            b.alphaValue = f.included ? 1 : 0.25
            b.toolTip = Paths.lastComponent(f.path) + (f.included ? "" : " (left out)") + "\nClick: leave out / take back. Option-click: show the picture."
            b.target = self
            b.action = #selector(faceClicked(_:))
            b.identifier = NSUserInterfaceItemIdentifier("\(row):\(g.faces.firstIndex { $0 === f } ?? 0)")
            b.widthAnchor.constraint(equalToConstant: 64).isActive = true
            b.heightAnchor.constraint(equalToConstant: 64).isActive = true
            strip.addArrangedSubview(b)
        }
        let picCount = Set(g.faces.map { $0.path }).count
        var t = "\(g.faces.count) face\(g.faces.count == 1 ? "" : "s") in \(picCount) picture\(picCount == 1 ? "" : "s")"
        if g.faces.count > 10 { t += " (the 10 clearest shown)" }
        let lab = NSTextField(labelWithString: t)
        lab.textColor = NSColor.secondaryLabelColor
        lab.font = NSFont.systemFont(ofSize: 11)
        let f = g.field
        f.placeholderString = g.suggestion.map { $0.1 < 0.75 ? String(format: "%@? (%.2f)", $0.0, $0.1) : "Name" } ?? "Name"
        if g.completion == nil {
            let nc = NameCompletion(f)
            nc.onReturn = { [weak self, weak g] in if let g = g { self?.name(g) } }
            g.completion = nc
        }
        let nameB = NSButton(title: "Name", target: self, action: #selector(nameClicked(_:)))
        let skipB = NSButton(title: "Skip", target: self, action: #selector(skipClicked(_:)))
        for b in [nameB, skipB] { b.bezelStyle = .rounded; b.tag = row }
        for v in [strip, lab, f, nameB, skipB] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6), strip.topAnchor.constraint(equalTo: cell.topAnchor, constant: 6),
            strip.trailingAnchor.constraint(lessThanOrEqualTo: f.leadingAnchor, constant: -10),
            lab.leadingAnchor.constraint(equalTo: strip.leadingAnchor), lab.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: 3),
            skipB.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6), skipB.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            nameB.trailingAnchor.constraint(equalTo: skipB.leadingAnchor, constant: -4), nameB.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            f.trailingAnchor.constraint(equalTo: nameB.leadingAnchor, constant: -6), f.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            f.widthAnchor.constraint(equalToConstant: 200),
        ])
        return cell
    }

    @objc private func faceClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let c = id.firstIndex(of: ":"),
              let r = Int(id[..<c]), let k = Int(id[id.index(after: c)...]), r < rows.count, k < rows[r].faces.count else { return }
        let f = rows[r].faces[k]
        if NSEvent.modifierFlags.contains(.option) {
            if let pane = Faces.frontPane { pane.navigate(to: Paths.parent(f.path), select: [f.path]); pane.view.window?.makeKeyAndOrderFront(nil) }
            return
        }
        f.included.toggle()
        sender.alphaValue = f.included ? 1 : 0.25
    }

    @objc private func nameClicked(_ sender: NSButton) { if sender.tag < rows.count { name(rows[sender.tag]) } }

    @objc private func skipClicked(_ sender: NSButton) {
        guard sender.tag < rows.count else { return }
        rows[sender.tag].done = "skipped"
        reloadRows(force: true)
    }

    /// Store the group's faces (the best 10 kept in) for the name typed (or the suggestion).
    private func name(_ g: Group) {
        var n = g.field.stringValue.trimmingCharacters(in: .whitespaces)
        if n.isEmpty, let s = g.suggestion, s.1 < 0.75 { n = s.0 }
        guard !n.isEmpty else { NSSound.beep(); return }
        if let p = Faces.shared.db.person(named: n) { n = p.name }     // the database's spelling
        let use = g.faces.filter { $0.included }
        guard !use.isEmpty else { NSSound.beep(); return }
        g.done = n
        reloadRows(force: true)
        let tag = tagBox.state == .on
        UserDefaults.standard.set(tag, forKey: "review.tag")
        let store = use.sorted { $0.score > $1.score }.prefix(10)
        let name = n
        Faces.shared.queue.async {
            let db = Faces.shared.db
            for f in store { db.addFace(person: name, vector: f.vector, source: f.path, box: f.box, score: f.score) }
            PreviewFaces.shared.forgetAll()
            App.log.info("FACES review: \(store.count) faces stored for a person")
            var written = 0, failedN = 0
            if tag {
                for p in Set(use.map { $0.path }).sorted() {
                    guard let f = use.first(where: { $0.path == p }) else { continue }
                    let cur = App.ops.readMetadataValues([p])[p].map { MetaPlan.current(.personsShown, in: $0) } ?? ""
                    let old = MetaPlan.listValues(cur)
                    let new = FaceWalk.appendPersons(old, [name])
                    guard new.count > old.count else { continue }
                    var c = MetaChange()
                    c.set[.personsShown] = new.joined(separator: ", ")
                    let r = BackgroundMetaWriter.shared.queue.sync { App.ops.writeMetadata(f.members, change: c) }
                    if r.failed.isEmpty { written += 1 } else { failedN += 1 }
                }
            }
            DispatchQueue.main.async {
                var t = "\(name): \(store.count) face\(store.count == 1 ? "" : "s") stored"
                if tag { t += "; Persons Shown added to \(written) picture\(written == 1 ? "" : "s")" + (failedN > 0 ? ", \(failedN) could not be written" : "") }
                self.info.stringValue = t + "."
                // Other groups may now be that person: their suggestions are worked out again.
                self.reloadRows(force: true)
            }
        }
    }
}

extension BrowserPane {
    /// Right-click > Review Unknown Faces: the selected pictures' unknown faces, grouped by person.
    @objc func reviewUnknownFaces(_ sender: Any?) {
        let pics = selectedPictures.map { $0.path }
        guard !pics.isEmpty else { NSSound.beep(); return }
        FaceReviewWindow.show(pictures: pics)
    }
}
