// GoodbyeTrainings.swift  (PhotoLab P24, PLAN.md section 4)
// Saved Goodbye Drill trainings ("Bob", "Mary", "Stage presenters"): a few bad faces each, kept as
// files in PhotoLab's Goodbye folder (Application Support/PhotoLab/Goodbye/<name>.json), so they are
// made once at home and used on the road (Export PhotoLab Data takes them along).
// The Trainings window: the list of trainings (New, Delete), the chosen one's name, person and
// strictness, and its bad faces. Bad shots are added by dropping pictures on the list, or from a pane:
// right-click > Teach Goodbye Drill. From each picture the training takes its person's face (with a
// person set), else the biggest face; a wrong one is taken off with Delete.

import AppKit

enum TrainingStore {
    static var dir: String { return Paths.join(App.files.supportDir, "Goodbye") }

    static func fileName(_ name: String) -> String {
        let safe = name.map { c -> Character in "/:\\".contains(c) ? "-" : c }
        return String(safe).trimmingCharacters(in: .whitespaces) + ".json"
    }

    static func all() -> [GoodbyeTraining] {
        return App.files.list(dir).filter { $0.hasSuffix(".json") }.compactMap { load(Paths.join(dir, $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func load(_ path: String) -> GoodbyeTraining? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(GoodbyeTraining.self, from: d)
    }

    static func named(_ n: String) -> GoodbyeTraining? { return load(Paths.join(dir, fileName(n))) }

    @discardableResult
    static func save(_ t: GoodbyeTraining) -> Bool {
        _ = App.files.makeDir(dir)
        guard let d = try? JSONEncoder().encode(t) else { return false }
        return App.files.writeData(d, to: Paths.join(dir, fileName(t.name)))
    }

    static func delete(_ name: String) { App.files.removeOwned(Paths.join(dir, fileName(name))) }

    /// A bad example from a picture: its person's face (or the biggest one). Off the main thread.
    static func examples(from path: String, person: String?) -> [GoodbyeTraining.Example] {
        let res = Faces.shared.analyze(FaceWorkItem(id: 0, path: path, screen: false), clip: true)
        guard let p = res.picture, !res.faces.isEmpty else { return [] }
        var pick = res.faces
        if let who = person?.lowercased() {
            pick = pick.filter { $0.label?.lowercased() == who }
        } else if let big = pick.max(by: { ($0.face.box[2] - $0.face.box[0]) < ($1.face.box[2] - $1.face.box[0]) }) {
            pick = [big]
        }
        return pick.compactMap { f in
            let d = f.drill(pictureWidth: p.width)
            guard !d.geometry.isEmpty || d.clip != nil else { return nil }
            var thumb: String? = nil
            if let c = f.crop, let rep = NSBitmapImageRep(cgImage: c).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) {
                thumb = rep.base64EncodedString()
            }
            return GoodbyeTraining.Example(picture: Paths.lastComponent(path), geometry: d.geometry, clip: d.clip, thumb: thumb,
                                           added: Date().timeIntervalSince1970)
        }
    }
}

final class TrainingsWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static var current: TrainingsWindow?

    static func show(adding pictures: [String] = []) {
        let w = current ?? TrainingsWindow()
        current = w
        w.reloadList()
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        if !pictures.isEmpty { w.add(pictures) }
    }

    private var trainings: [GoodbyeTraining] = []
    private var cur: GoodbyeTraining?
    private let list = NSTableView()
    private let examples = TrainingExamplesTable()
    private let nameField = NSTextField()
    private let personField = NSTextField()
    private var personCompletion: NameCompletion?
    private let strict = NSPopUpButton()
    private let info = NSTextField(labelWithString: "")
    private var busy = 0

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 460), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Goodbye Drill Trainings"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 600, height: 360)
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabGoodbyeTrainings") { w.center() }
        w.setFrameAutosaveName("PhotoLabGoodbyeTrainings")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func scroll(_ t: NSTableView, _ rowHeight: CGFloat) -> NSScrollView {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.resizingMask = .autoresizingMask
        t.addTableColumn(col)
        t.headerView = nil
        t.rowHeight = rowHeight
        t.usesAlternatingRowBackgroundColors = true
        t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        t.dataSource = self
        t.delegate = self
        let s = NSScrollView()
        s.documentView = t
        s.hasVerticalScroller = true
        s.borderType = .bezelBorder
        return s
    }

    private func build() {
        guard let c = window?.contentView else { return }
        let listScroll = scroll(list, 20)
        let exScroll = scroll(examples, 58)
        examples.allowsMultipleSelection = true
        examples.onDelete = { [weak self] in self?.removeExamples() }
        examples.onDrop = { [weak self] paths in self?.add(paths) }
        let newB = NSButton(title: "New", target: self, action: #selector(newTraining(_:)))
        let delB = NSButton(title: "Delete", target: self, action: #selector(deleteTraining(_:)))
        for b in [newB, delB] { b.bezelStyle = .rounded }
        nameField.placeholderString = "Name (e.g. Bob)"
        nameField.delegate = self
        personField.placeholderString = "Everyone (or type a person)"
        personCompletion = NameCompletion(personField)
        personCompletion?.onChange = { [weak self] in self?.fieldsChanged() }
        personCompletion?.onReturn = { [weak self] in self?.fieldsChanged() }
        strict.addItems(withTitles: ["Loose (marks fewer)", "Normal", "Strict (marks more)"])
        strict.target = self
        strict.action = #selector(fieldsChanged)
        info.textColor = NSColor.secondaryLabelColor
        info.lineBreakMode = .byWordWrapping
        info.maximumNumberOfLines = 3
        info.stringValue = "Drop a few bad shots on the list on the right (or right-click pictures > Teach Goodbye Drill). 1 to 10 is enough."
        let lab = { (t: String) -> NSTextField in NSTextField(labelWithString: t) }
        let form = NSGridView(views: [[lab("Name:"), nameField], [lab("Only for:"), personField], [lab("Strictness:"), strict]])
        form.column(at: 0).xPlacement = .trailing
        form.rowSpacing = 6
        for v in [listScroll, newB, delB, form, exScroll, info] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: c.topAnchor, constant: 8), listScroll.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8),
            listScroll.widthAnchor.constraint(equalToConstant: 190),
            newB.topAnchor.constraint(equalTo: listScroll.bottomAnchor, constant: 6), newB.leadingAnchor.constraint(equalTo: listScroll.leadingAnchor),
            delB.centerYAnchor.constraint(equalTo: newB.centerYAnchor), delB.leadingAnchor.constraint(equalTo: newB.trailingAnchor, constant: 6),
            newB.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -8),
            form.topAnchor.constraint(equalTo: c.topAnchor, constant: 8), form.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 12),
            form.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            exScroll.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 10), exScroll.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            exScroll.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            info.topAnchor.constraint(equalTo: exScroll.bottomAnchor, constant: 6), info.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            info.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8), info.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -8),
        ])
        list.target = self
        list.action = #selector(listClicked(_:))
    }

    private func reloadList(select name: String? = nil) {
        trainings = TrainingStore.all()
        list.reloadData()
        let n = name ?? cur?.name
        if let n = n, let i = trainings.firstIndex(where: { $0.name == n }) {
            list.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            cur = trainings[i]
        } else {
            cur = trainings.first
            if cur != nil { list.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        }
        showCurrent()
    }

    private func showCurrent() {
        nameField.stringValue = cur?.name ?? ""
        personField.stringValue = cur?.person ?? ""
        strict.selectItem(at: cur?.sensitivity ?? 1)
        for v in [nameField, personField, strict] as [NSControl] { v.isEnabled = cur != nil }
        examples.examples = cur?.examples ?? []
        examples.reloadData()
    }

    @objc private func listClicked(_ sender: Any?) {
        let r = list.selectedRow
        guard r >= 0, r < trainings.count else { return }
        cur = trainings[r]
        showCurrent()
    }

    @objc private func newTraining(_ sender: Any?) {
        var n = "New training", k = 2
        while TrainingStore.named(n) != nil { n = "New training \(k)"; k += 1 }
        let t = GoodbyeTraining(name: n)
        TrainingStore.save(t)
        reloadList(select: n)
        window?.makeFirstResponder(nameField)
    }

    @objc private func deleteTraining(_ sender: Any?) {
        guard let t = cur else { return }
        let a = NSAlert()
        a.messageText = "Delete the training \"\(t.name)\"?"
        a.informativeText = "Its \(t.examples.count) bad face\(t.examples.count == 1 ? "" : "s") go with it. Pictures already marked stay marked."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        TrainingStore.delete(t.name)
        cur = nil
        reloadList()
    }

    func controlTextDidEndEditing(_ obj: Notification) { if (obj.object as AnyObject?) === nameField { fieldsChanged() } }

    @objc private func fieldsChanged() {
        guard var t = cur else { return }
        let old = t.name
        let n = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty && n != old {
            if TrainingStore.named(n) != nil { FaceWindow.alert("There is a training called \"\(n)\" already", "Choose another name."); nameField.stringValue = old; return }
            t.name = n
        }
        let p = personField.stringValue.trimmingCharacters(in: .whitespaces)
        t.person = p.isEmpty ? nil : (Faces.shared.db.person(named: p)?.name ?? p)
        t.sensitivity = strict.indexOfSelectedItem
        guard t != cur! else { return }
        TrainingStore.save(t)
        if t.name != old { TrainingStore.delete(old) }
        cur = t
        reloadList(select: t.name)
    }

    /// Bad shots added to the chosen training (a new one when there is none).
    func add(_ pictures: [String]) {
        if cur == nil { newTraining(nil) }
        guard let t = cur else { return }
        let pics = FacePictures.choose(pictures.filter { PhotoFormats.isImage(Paths.lastComponent($0)) && !PhotoFormats.isSidecar(Paths.lastComponent($0)) },
                                       isRaw: { PhotoFormats.isRaw(Paths.lastComponent($0)) })
        guard !pics.isEmpty else { return }
        busy += 1
        info.stringValue = "Reading \(pics.count) picture\(pics.count == 1 ? "" : "s")\u{2026}"
        let person = t.person, name = t.name
        DispatchQueue.global(qos: .userInitiated).async {
            var ex: [GoodbyeTraining.Example] = []
            var none = 0
            for p in pics {
                let e = TrainingStore.examples(from: p, person: person)
                if e.isEmpty { none += 1 }
                ex += e
            }
            DispatchQueue.main.async {
                self.busy -= 1
                guard var t2 = TrainingStore.named(name) else { return }
                t2.examples += ex
                TrainingStore.save(t2)
                self.cur = t2
                self.reloadList(select: name)
                var msg = "\(ex.count) bad face\(ex.count == 1 ? "" : "s") added to \(name)."
                if none > 0 { msg += " \(none) picture\(none == 1 ? "" : "s") had no " + (person.map { "face of \($0)" } ?? "face") + "." }
                if ClipEngine.modelPath(faceModels: Faces.shared.modelsDir) == nil { msg += " (Without the CLIP model the training uses the face's shape only.)" }
                self.info.stringValue = msg
            }
        }
    }

    private func removeExamples() {
        guard var t = cur else { return }
        let rows = examples.selectedRowIndexes
        t.examples = t.examples.enumerated().filter { !rows.contains($0.offset) }.map { $0.element }
        TrainingStore.save(t)
        cur = t
        reloadList(select: t.name)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return tableView === list ? trainings.count : examples.examples.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === list {
            let t = trainings[row]
            let tf = NSTextField(labelWithString: t.name + "  (\(t.examples.count))")
            tf.lineBreakMode = .byTruncatingTail
            tf.toolTip = (t.person.map { "Only for \($0)" } ?? "For everyone") + ", \(t.examples.count) bad faces"
            return tf
        }
        let e = examples.examples[row]
        let cell = NSTableCellView()
        let iv = NSImageView()
        if let b = e.thumb, let d = Data(base64Encoded: b) { iv.image = NSImage(data: d) }
        let tf = NSTextField(labelWithString: e.picture + (e.clip == nil ? "" : "  \u{00B7} CLIP"))
        tf.lineBreakMode = .byTruncatingMiddle
        for v in [iv, tf] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 54), iv.heightAnchor.constraint(equalToConstant: 54),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 8), tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            tf.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
        ])
        return cell
    }

    func windowWillClose(_ notification: Notification) {
        if let w = window { w.makeFirstResponder(nil) }       // a name being typed is kept
        TrainingsWindow.current = nil
        GoodbyeDrillWindow.trainingsChanged()
    }
}

/// The bad faces of a training: Delete takes the selected ones off; pictures dropped are added.
final class TrainingExamplesTable: NSTableView {
    var examples: [GoodbyeTraining.Example] = []
    var onDelete: (() -> Void)?
    var onDrop: (([String]) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?(); return }
        super.keyDown(with: event)
    }
    private func paths(_ s: NSDraggingInfo) -> [String] {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.map { $0.path }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return paths(sender).isEmpty ? [] : .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return paths(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = paths(sender)
        guard !p.isEmpty else { return false }
        onDrop?(p)
        return true
    }
}

extension BrowserPane {
    /// Right-click > Teach Goodbye Drill: the selected pictures are bad shots for the chosen training.
    @objc func teachGoodbyeDrill(_ sender: Any?) {
        let pics = selectedPictures.map { $0.path }
        guard !pics.isEmpty else { NSSound.beep(); return }
        TrainingsWindow.show(adding: pics)
    }
}
