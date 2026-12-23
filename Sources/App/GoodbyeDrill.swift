// GoodbyeDrill.swift  (PhotoLab P24, PLAN.md section 4)
// The Goodbye Drill: goes through pictures and marks the obviously bad ones, so the stills director has
// fewer to go through for her selects (it never picks good ones). Untrained it uses closed eyes (the
// face tool's Tag on Ingest), "unusual for that person" (mouth mid-word, tongue, grimace: each person
// against their own other frames in the job - GoodbyeModel.swift) and, when turned on, looking away,
// no sharp face, too dark / too bright. A saved training (GoodbyeTrainings.swift, e.g. "Bob") makes it
// better: faces more like that training's bad shots than like the person's usual go too.
// For everyone, or only for the people named.
// Pictures: a folder (sub-folders too), the selection of a pane (right-click > Goodbye Drill), and
// "Keep watching" picks up new pictures as they arrive (a card being ingested, tethering, FTP): the
// folder is looked at every 5 seconds (FSEvents miss changes made by other Macs on a share), and a
// picture is read once its size has stopped changing.
// Marking: a colour class (Gray by default - the face tool's label was a grey "Trash"), written
// through PhotoLab's checked metadata writer to the picture and its RAW / JPEG; or only listed.
// The list: a click shows the picture with its faces, a double-click shows it in PhotoLab, Unmark
// takes the colour class off the selected ones and keeps their faces as good examples (alpha.172).

import AppKit

final class GoodbyeDrillWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: GoodbyeDrillWindow?

    static func show(folder: String?) {
        let w = current ?? GoodbyeDrillWindow()
        current = w
        if let f = folder, !w.running, w.selection.isEmpty, !w.touched { w.folderField.stringValue = f }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    /// Right-click > Goodbye Drill: these pictures (one per RAW+JPEG pair).
    static func show(pictures: [String]) {
        let w = current ?? GoodbyeDrillWindow()
        current = w
        if !w.running {
            w.selection = pictures
            w.updateSource()
        }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    private struct Hit {
        let path: String
        let members: [String]
        let reasons: [String]
        var unmarked = false
    }

    private var running = false
    private var touched = false
    private var selection: [String] = []
    private let stopFlag = AtomicInt()
    private var hits: [Hit] = []

    private let sourceLabel = NSTextField(labelWithString: "Folder:")
    private let folderField = FaceDropField()
    private let openButton = NSButton(title: "Open\u{2026}", target: nil, action: nil)
    private let watch = NSButton(checkboxWithTitle: "Keep watching the folder for new pictures", target: nil, action: nil)
    private let everyone = NSButton(radioButtonWithTitle: "Everyone", target: nil, action: nil)
    private let onlyNames = NSButton(radioButtonWithTitle: "Only these people:", target: nil, action: nil)
    private let namesField = NSTextField()
    private var namesCompletion: NameCompletion?
    private let eyes = NSButton(checkboxWithTitle: "Closed eyes: under", target: nil, action: nil)
    private let eyeField = NSTextField()
    private let away = NSButton(checkboxWithTitle: "Looking away: more than", target: nil, action: nil)
    private let yawField = NSTextField()
    private let blur = NSButton(checkboxWithTitle: "No sharp face: sharpness under", target: nil, action: nil)
    private let sharpField = NSTextField()
    private let expo = NSButton(checkboxWithTitle: "Too dark (brightness under", target: nil, action: nil)
    private let darkField = NSTextField()
    private let brightField = NSTextField()
    private let minFaceField = NSTextField()
    private let markPopup = NSPopUpButton()
    private let unusualBox = NSButton(checkboxWithTitle: "Unusual for that person (mouth mid-word, tongue out, grimace...):", target: nil, action: nil)
    private let unusualLevel = NSPopUpButton()
    private let trainingPopup = NSPopUpButton()

    /// The drill as it is set now (Test on Finished Jobs): the open window's settings, else the saved ones.
    static var currentSettings: GoodbyeSettings { return current?.settings() ?? GoodbyeSettings.saved }

    /// The Trainings window changed the list.
    static func trainingsChanged() { current?.fillTrainings() }

    private func fillTrainings() {
        let keep = trainingPopup.titleOfSelectedItem
        trainingPopup.removeAllItems()
        trainingPopup.addItem(withTitle: "None (untrained)")
        for t in TrainingStore.all() { trainingPopup.addItem(withTitle: t.name) }
        trainingPopup.menu?.addItem(NSMenuItem.separator())
        trainingPopup.addItem(withTitle: "Manage Trainings\u{2026}")
        if let k = keep, trainingPopup.item(withTitle: k) != nil, !k.hasPrefix("Manage") { trainingPopup.selectItem(withTitle: k) }
    }

    @objc private func trainingChosen(_ sender: Any?) {
        if trainingPopup.indexOfSelectedItem == trainingPopup.numberOfItems - 1 {
            trainingPopup.selectItem(at: 0)
            TrainingsWindow.show()
        }
    }

    private var chosenTraining: GoodbyeTraining? {
        let i = trainingPopup.indexOfSelectedItem
        guard i > 0, i < trainingPopup.numberOfItems - 1, let n = trainingPopup.titleOfSelectedItem else { return nil }
        return TrainingStore.named(n)
    }
    private let goButton = NSButton(title: "Go!", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let unmarkButton = NSButton(title: "Unmark: It's Good", target: nil, action: nil)
    private let table = NSTableView()
    private let imageView = MarkedImageView()
    private let info = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Goodbye Drill"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 700, height: 480)
        super.init(window: w)
        w.delegate = self
        build()
        load(GoodbyeSettings.saved)
        if !w.setFrameUsingName("PhotoLabGoodbyeDrill") { w.center() }
        w.setFrameAutosaveName("PhotoLabGoodbyeDrill")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func small(_ f: NSTextField, _ w: CGFloat = 54) -> NSTextField {
        f.widthAnchor.constraint(equalToConstant: w).isActive = true
        f.alignment = .right
        return f
    }

    private func row(_ v: [NSView]) -> NSStackView {
        let r = NSStackView(views: v)
        r.orientation = .horizontal
        r.spacing = 6
        r.alignment = .centerY
        return r
    }

    private func label(_ t: String) -> NSTextField { return NSTextField(labelWithString: t) }

    private func build() {
        guard let c = window?.contentView else { return }
        let head = label("Goodbye Drill")
        head.font = NSFont.boldSystemFont(ofSize: 17)
        let sep = NSBox()
        sep.boxType = .separator
        folderField.placeholderString = "The folder (drop it here)"
        folderField.onChange = { [weak self] in self?.touched = true; self?.selection = []; self?.updateSource() }
        folderField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        openButton.target = self; openButton.action = #selector(chooseFolder(_:)); openButton.bezelStyle = .rounded
        watch.toolTip = "New pictures are picked up as they arrive (at once when PhotoLab copied them here, on this Mac or another of the lab network; otherwise as soon as a watched folder reports a change - on a share the file server sends the notice; a folder that can't be watched is looked at every 5 seconds), until Stop."
        everyone.target = self; everyone.action = #selector(whoChanged(_:))
        onlyNames.target = self; onlyNames.action = #selector(whoChanged(_:))
        namesField.placeholderString = "Type part of a name (Ann, Bob...)"
        namesCompletion = NameCompletion(namesField, list: true)
        namesField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        eyes.toolTip = "The face tool's eye value (open above 0.262, squinting 0.24-0.262, closed under 0.24). Its Tag on Ingest marked 0.25 and under."
        away.toolTip = "How far the head is turned left or right (the face tool's pan), from the 68 landmarks."
        blur.toolTip = "Marks the picture when none of its faces is sharp. The values are shown in the list's tooltips - measure a few sharp and soft shots first."
        expo.toolTip = "Brightness 0-255 over the whole picture; burnt out = share of pixels at 250 or more."
        minFaceField.toolTip = "Faces narrower than this % of the picture's width are left out (people far in the background). 0 = every face."
        unusualLevel.addItems(withTitles: ["Loose (only the wildest)", "Normal", "Strict (marks more)"])
        unusualBox.toolTip = "Off since alpha.172: at a lectern a normal smile, a word or a turned head is \"unusual\", so it marks many good shots. Each person is compared with their own other frames in the job (8 or more of them): the mouth's shape from the face's 68 points, and with the CLIP model how the face looks."
        trainingPopup.target = self
        trainingPopup.action = #selector(trainingChosen(_:))
        trainingPopup.toolTip = "A saved training: a few bad shots it learns from (Faces > Goodbye Drill, Manage Trainings, or right-click pictures > Teach Goodbye Drill)."
        fillTrainings()
        markPopup.addItem(withTitle: "Only list them")
        for (i, n) in Prefs.colorClassNames.enumerated() { markPopup.addItem(withTitle: "Colour class \(i + 1): \(n)") }
        unmarkButton.toolTip = "A false alarm: the colour class comes off, and the face is kept as an example of a good one (Faces > Teach Goodbye Drill)."
        for (b, s) in [(goButton, #selector(go(_:))), (stopButton, #selector(stop(_:))), (unmarkButton, #selector(unmark(_:)))] {
            b.target = self; b.action = s; b.bezelStyle = .rounded
        }
        stopButton.isEnabled = false
        goButton.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let rows: [NSView] = [
            row([sourceLabel, folderField, openButton]),
            row([watch, NSView()]),
            row([label("Whose faces:"), everyone, onlyNames, namesField]),
            row([eyes, small(eyeField), label("(face tool: 0.25)"), NSView(), label("Leave out faces under"), small(minFaceField, 40), label("% wide")]),
            row([unusualBox, unusualLevel, NSView()]),
            row([away, small(yawField, 40), label("degrees"), NSView()]),
            row([blur, small(sharpField), NSView()]),
            row([expo, small(darkField, 40), label(") or too bright (burnt out over"), small(brightField, 40), label("%)"), NSView()]),
            row([label("Training:"), trainingPopup, NSView(), label("Mark them:"), markPopup]),
            row([goButton, stopButton]),
        ]
        let top = NSStackView(views: [head, sep] + rows)
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 6
        for v in [sep] + rows { v.leadingAnchor.constraint(equalTo: top.leadingAnchor).isActive = true; v.trailingAnchor.constraint(equalTo: top.trailingAnchor).isActive = true }

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("p"))
        col.title = "Picture"
        col.width = 220
        let col2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("r"))
        col2.title = "Why"
        col2.width = 220
        table.addTableColumn(col)
        table.addTableColumn(col2)
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(reveal(_:))
        let sc = NSScrollView()
        sc.documentView = table
        sc.hasVerticalScroller = true
        sc.borderType = .bezelBorder
        info.lineBreakMode = .byTruncatingMiddle
        info.textColor = NSColor.secondaryLabelColor
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progress.style = .bar
        progress.isIndeterminate = false
        imageView.onClick = { [weak self] in
            guard let s = self, let im = s.imageView.image else { return }
            LargeFacePicture.show(im, faces: s.imageView.faces, title: "Goodbye Drill")
        }
        for v in [top, sc, imageView, unmarkButton, info, progress] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: c.topAnchor, constant: 8),
            top.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8), top.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            sc.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            sc.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8),
            sc.widthAnchor.constraint(equalTo: c.widthAnchor, multiplier: 0.5, constant: -12),
            unmarkButton.topAnchor.constraint(equalTo: sc.bottomAnchor, constant: 6),
            unmarkButton.leadingAnchor.constraint(equalTo: sc.leadingAnchor),
            imageView.topAnchor.constraint(equalTo: sc.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: sc.trailingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            imageView.bottomAnchor.constraint(equalTo: unmarkButton.bottomAnchor),
            info.topAnchor.constraint(equalTo: unmarkButton.bottomAnchor, constant: 6),
            info.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8), info.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            progress.topAnchor.constraint(equalTo: info.bottomAnchor, constant: 4),
            progress.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8), progress.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            progress.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -8),
        ])
        info.stringValue = "Marks the pictures to say goodbye to. Nothing is moved or deleted."
    }

    // MARK: Settings

    private func load(_ s: GoodbyeSettings) {
        eyes.state = s.closedEyes ? .on : .off
        eyeField.stringValue = String(format: "%.3f", s.eyeLimit)
        away.state = s.lookAway ? .on : .off
        yawField.stringValue = String(format: "%.0f", s.yawLimit)
        blur.state = s.blurry ? .on : .off
        sharpField.stringValue = String(format: "%.0f", s.sharpLimit)
        expo.state = s.exposure ? .on : .off
        darkField.stringValue = String(format: "%.0f", s.darkLimit)
        brightField.stringValue = String(format: "%.0f", s.brightLimit * 100)
        minFaceField.stringValue = String(format: "%.0f", s.minFace * 100)
        namesField.stringValue = s.names.joined(separator: ", ")
        (s.names.isEmpty ? everyone : onlyNames).state = .on
        namesField.isEnabled = !s.names.isEmpty
        unusualBox.state = s.unusual ? .on : .off
        unusualLevel.selectItem(at: s.unusualLevel)
        if let t = s.training, trainingPopup.item(withTitle: t) != nil { trainingPopup.selectItem(withTitle: t) }
        let mark = UserDefaults.standard.object(forKey: "goodbye.mark") as? Int ?? 8
        markPopup.selectItem(at: max(0, min(mark, markPopup.numberOfItems - 1)))
    }

    private func settings() -> GoodbyeSettings {
        func num(_ f: NSTextField, _ d: Float) -> Float { return Float(f.stringValue.replacingOccurrences(of: ",", with: ".")) ?? d }
        var s = GoodbyeSettings()
        s.closedEyes = eyes.state == .on
        s.eyeLimit = num(eyeField, 0.25)
        s.lookAway = away.state == .on
        s.yawLimit = num(yawField, 30)
        s.blurry = blur.state == .on
        s.sharpLimit = num(sharpField, 40)
        s.exposure = expo.state == .on
        s.darkLimit = num(darkField, 35)
        s.brightLimit = num(brightField, 5) / 100
        s.minFace = num(minFaceField, 0) / 100
        s.names = onlyNames.state == .on ? FaceWalk.names(namesField.stringValue) : []
        s.unusual = unusualBox.state == .on
        s.unusualLevel = unusualLevel.indexOfSelectedItem
        s.training = chosenTraining?.name
        return s
    }

    @objc private func whoChanged(_ sender: Any?) { namesField.isEnabled = onlyNames.state == .on }

    private func updateSource() {
        if selection.isEmpty {
            sourceLabel.stringValue = "Folder:"
            watch.isEnabled = true
        } else {
            sourceLabel.stringValue = "\(selection.count) selected picture\(selection.count == 1 ? "" : "s") - or a folder:"
            folderField.stringValue = ""
            watch.state = .off
            watch.isEnabled = false
        }
    }

    @objc private func chooseFolder(_ sender: Any?) {
        guard let win = window else { return }
        _ = win
        FolderChooser.begin(FolderChooser.folderOptions("Choose a Folder", start: folderField.stringValue)) { r in
            if let path = r.first { self.folderField.stringValue = path; self.touched = true; self.selection = []; self.updateSource() }
        }
    }

    // MARK: List

    func numberOfRows(in tableView: NSTableView) -> Int { return hits.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let h = hits[row]
        let t = tableColumn?.identifier.rawValue == "p" ? Paths.lastComponent(h.path) : h.reasons.joined(separator: "; ")
        let tf = NSTextField(labelWithString: t)
        tf.lineBreakMode = .byTruncatingMiddle
        tf.textColor = h.unmarked ? NSColor.secondaryLabelColor : NSColor.labelColor
        tf.toolTip = h.path + "\n" + h.reasons.joined(separator: "\n") + (h.unmarked ? "\n(unmarked)" : "")
        return tf
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard table.selectedRowIndexes.count == 1, let r = table.selectedRowIndexes.first, r < hits.count else { return }
        let path = hits[r].path
        DispatchQueue.global(qos: .userInitiated).async {
            let res = Faces.shared.analyze(FaceWorkItem(id: 0, path: path, screen: false))
            DispatchQueue.main.async {
                guard self.table.selectedRowIndexes.first == r else { return }
                self.imageView.image = res.picture
                self.imageView.faces = res.faces
            }
        }
    }

    @objc private func reveal(_ sender: Any?) {
        let r = table.clickedRow
        guard r >= 0, r < hits.count else { return }
        let p = hits[r].path
        if let pane = Faces.frontPane { pane.navigate(to: Paths.parent(p), select: [Paths.lastComponent(p)]); pane.view.window?.makeKeyAndOrderFront(nil) }
        else { PhotoLabReveal.show(p) }
    }

    /// The colour class off the selected pictures (a false alarm).
    @objc private func unmark(_ sender: Any?) {
        let rows = table.selectedRowIndexes.filter { $0 < hits.count && !hits[$0].unmarked }
        guard !rows.isEmpty else { NSSound.beep(); return }
        // alpha.172: a false alarm is worth keeping - the face is saved as a good one (Teach Goodbye Drill).
        let good = rows.map { hits[$0].path }
        guard markPopup.indexOfSelectedItem > 0 else {
            for i in rows { hits[i].unmarked = true }
            table.reloadData()
            info.stringValue = "Saving \(rows.count) as good\u{2026}"
            GoodbyeExampleStore.teach(good, .good, source: "unmark") { m in self.info.stringValue = m }
            return
        }
        let files = rows.flatMap { hits[$0].members }
        var c = MetaChange()
        c.colorClass = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let r = FilesWritten.writeGroups(files.map { (image: $0, change: c) })
            DispatchQueue.main.async {
                for i in rows { self.hits[i].unmarked = true }
                self.table.reloadData()
                let said = r.failed.isEmpty ? "Unmarked \(rows.count)." : "\(r.failed.count) could not be unmarked."
                self.info.stringValue = said
                GoodbyeExampleStore.teach(good, .good, source: "unmark") { m in
                    if !self.running { self.info.stringValue = said + " " + m }
                }
            }
        }
    }

    // MARK: The run

    @objc private func stop(_ sender: Any?) {
        stopFlag.value = 1
        goButton.title = "Stopping\u{2026}"
        stopButton.isEnabled = false
    }

    func windowWillClose(_ notification: Notification) {
        if running { stopFlag.value = 1 }
        GoodbyeDrillWindow.current = nil
    }

    private func say(_ t: String) { DispatchQueue.main.async { self.info.stringValue = t } }

    @objc private func go(_ sender: Any?) {
        guard !running else { return }
        let s = settings()
        GoodbyeSettings.saved = s
        let mark = markPopup.indexOfSelectedItem
        UserDefaults.standard.set(mark, forKey: "goodbye.mark")
        guard s.closedEyes || s.lookAway || s.blurry || s.exposure || s.unusual || s.training != nil else { FaceWindow.alert("Nothing to look for", "Tick at least one rule."); return }
        let root = folderField.stringValue.trimmingCharacters(in: .whitespaces)
        let pics = selection
        if pics.isEmpty {
            var d: ObjCBool = false
            guard !root.isEmpty, FileManager.default.fileExists(atPath: root, isDirectory: &d), d.boolValue, !VirtualPlaces.isVirtual(root) else {
                FaceWindow.alert("Choose a folder first", "Type it, drop it on the field, or press Open. Or right-click pictures in PhotoLab > Goodbye Drill.")
                return
            }
        }
        if !s.names.isEmpty {
            let missing = s.names.filter { Faces.shared.db.person(named: $0) == nil }
            if !missing.isEmpty { FaceWindow.alert("Not in the face database: \(missing.joined(separator: ", "))", "Type the names as the Database Manager shows them."); return }
        }
        let keepWatching = watch.state == .on && pics.isEmpty
        let training = chosenTraining
        running = true
        stopFlag.value = 0
        goButton.title = keepWatching ? "Watching\u{2026}" : "Working\u{2026}"
        stopButton.isEnabled = true
        hits = []
        table.reloadData()
        progress.doubleValue = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let msg = self.run(root: root, pictures: pics, settings: s, mark: mark, watch: keepWatching, training: training)
            DispatchQueue.main.async {
                self.running = false
                self.goButton.title = "Go!"
                self.stopButton.isEnabled = false
                self.info.stringValue = msg
            }
        }
    }

    /// Off the main thread. Every picture is analysed once; the judgement looks at the whole job (a
    /// person's frames are compared with each other), so it is made again as pictures come in - every
    /// 25 pictures, at the end, and in every watching round. A picture once marked stays marked.
    private func run(root: String, pictures: [String], settings s: GoodbyeSettings, mark: Int, watch: Bool, training: GoodbyeTraining?) -> String {
        let stop = { self.stopFlag.value != 0 }
        var seen = Set<String>()
        var sizes: [String: Int64] = [:]             // watching: size at the last look
        var done = 0, marked = 0, problems = 0
        var job: [DrillPicture] = []
        var decided = Set<Int>()                     // pictures in the list (and marked)
        let known = { (n: String) in PhotoFormats.isImage(n) || PhotoFormats.isSidecar(n) }
        let useClip = ClipEngine.modelPath(faceModels: Faces.shared.modelsDir) != nil
        let tree = FolderTreeWatch(root: root)
        // Watching: a notice that a folder under the root changed (a copy or ingest here, or another
        // PhotoLab of the lab network) wakes the next round at once instead of after 5 seconds.
        let wake = DispatchSemaphore(value: 0)
        // alpha.88 (user: no polling where notices work): every folder of the tree is watched - the watch
        // starts just before the folder is listed - and a round lists again only the folders that reported
        // a change (on a share the file server sends the notices). With nothing else to wait for, the drill
        // sleeps until a notice; the 5-second rounds remain only while a picture is still being written or
        // some folder could not be watched.
        let dirtyLock = NSLock()
        var dirty = Set<String>()
        func noteChanged(_ f: [String]) { dirtyLock.lock(); dirty.formUnion(f); dirtyLock.unlock(); wake.signal() }
        var watches: FolderWatchSet? = nil
        var willList: ((String) -> Void)? = nil
        if watch && pictures.isEmpty {
            let w = FolderWatchSet(limit: 300, onChange: { f in noteChanged([f]) })
            watches = w
            willList = { f in _ = w.add(f) }
        }
        defer { watches?.cancelAll() }
        var unwatched = 0
        var stillWriting = 0
        var observers: [NSObjectProtocol] = []
        if watch {
            let under = { (f: String) in f == root || f.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
            for name in [Notification.Name.findFoldersChanged, .photoLabNewFiles] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { n in
                    let named = (n.userInfo?["folders"] as? [String] ?? []).filter(under)
                    if !named.isEmpty { noteChanged(named) }
                })
            }
        }
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        func groupsNow() -> [FaceGroup] {
            if !pictures.isEmpty {
                return FacePictures.choose(pictures, isRaw: { PhotoFormats.isRaw(Paths.lastComponent($0)) }).map { p in
                    let dir = Paths.parent(p)
                    let base = FaceWalk.baseName(Paths.lastComponent(p), known: known).lowercased()
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    let members = names.filter { !$0.hasPrefix(".") && known($0) && FaceWalk.baseName($0, known: known).lowercased() == base }
                        .map { Paths.join(dir, $0) }
                    return FaceGroup(primary: p, members: members.isEmpty ? [p] : members)
                }
            }
            // alpha.61: the tree is kept between rounds; a round re-lists only the folders that changed.
            dirtyLock.lock(); let changed = dirty; dirty.removeAll(); dirtyLock.unlock()
            let trusted = watches?.watched.subtracting(changed) ?? []
            let listing = tree.scan(stop: stop, trusted: trusted, relist: changed,
                                    willList: willList)
            if let w = watches {
                w.keepOnly(Set(listing.keys))
                unwatched = listing.count - w.watched.intersection(listing.keys).count
            }
            if watch && tree.listed > 0 { App.log.info("GOODBYE watch round: \(tree.listed) of \(listing.count) folder(s) listed again") }
            return FaceWalk.groups(listing: listing, isRaw: { PhotoFormats.isRaw($0) }, isImage: { PhotoFormats.isImage($0) },
                                   isSidecar: { PhotoFormats.isSidecar($0) })
        }

        /// The judgement over everything so far; new goodbyes are marked and listed.
        func judge() {
            let why = GoodbyeJudge.decide(job, s, unusualLimit: s.unusualLimit, training: training)
            for i in why.keys.sorted() where !decided.contains(i) {
                decided.insert(i)
                let p = job[i]
                let pics = p.members.filter { PhotoFormats.isImage(Paths.lastComponent($0)) && !PhotoFormats.isSidecar(Paths.lastComponent($0)) }
                if mark > 0 {
                    var c = MetaChange()
                    c.colorClass = mark
                    let r = FilesWritten.writeGroups(pics.map { (image: $0, change: c) })
                    if r.failed.isEmpty { marked += 1 } else { problems += 1 }
                }
                let hit = Hit(path: p.path, members: pics, reasons: why[i] ?? [])
                DispatchQueue.main.async { self.hits.append(hit); self.table.reloadData() }
            }
        }

        repeat {
            let all = groupsNow().filter { !seen.contains($0.primary) }
            var ready: [FaceGroup] = []
            stillWriting = 0
            for g in all {
                // Watching: a picture still being written (its size changed since the last look) waits.
                var e: Int32 = 0
                let size = Sys.lstatInfo(g.primary, &e)?.size ?? -1
                if watch && sizes[g.primary] != size { sizes[g.primary] = size; stillWriting += 1; continue }
                ready.append(g)
            }
            if !ready.isEmpty { DispatchQueue.main.async { self.progress.maxValue = Double(done + ready.count) } }
            for (k, g) in ready.enumerated() {
                if stop() { break }
                seen.insert(g.primary)
                say("[\(done + 1)\(watch ? "" : " of \(ready.count)")] \(Paths.lastComponent(g.primary))")
                // Everyone is compared with everyone; "only these people" then picks their faces.
                let res = Faces.shared.analyze(FaceWorkItem(id: 0, path: g.primary, screen: false), clip: useClip)
                if res.engineMissing { return res.error ?? "The face engine could not start." }
                done += 1
                let d = done
                DispatchQueue.main.async { self.progress.doubleValue = Double(d) }
                if res.error != nil { problems += 1; continue }
                let pw = res.picture?.width ?? 1
                job.append(DrillPicture(path: g.primary, members: g.members, faces: res.faces.map { $0.drill(pictureWidth: pw) },
                                        meanLuma: res.meanLuma, burnt: res.burnt))
                if (k + 1) % 25 == 0 { judge() }
            }
            judge()
            if watch && !stop() {
                // alpha.89: folders over the watch limit (300, or the share's) are looked at every 5 s - said.
                let polled = unwatched > 0 ? " (\(unwatched) folder\(unwatched == 1 ? "" : "s") too many to watch: looked at every 5 s)" : ""
                say("Watching \(Paths.lastComponent(root)): \(done) pictures so far, \(decided.count) to say goodbye to" + polled)
                // Look again in 5 seconds, or at once on a notice (Stop is seen within half a second).
                // alpha.88: with every folder watched and nothing being written, only a notice (or Stop).
                let timed = watches == nil || unwatched > 0 || stillWriting > 0
                var waited = 0
                while !stop() && (!timed || waited < 10) {
                    if wake.wait(timeout: .now() + 0.5) == .success { break }
                    waited += 1
                }
            }
        } while watch && !stop()
        App.log.info("GOODBYE \(done) pictures, \(decided.count) goodbyes, \(marked) marked, \(problems) problems, clip \(useClip), trained \(training != nil)")
        let tail = mark > 0 ? "\(decided.count) to say goodbye to, \(marked) marked with colour class \(mark)" : "\(decided.count) to say goodbye to (listed only)"
        return (stop() ? "Stopped. " : "Done. ") + "\(done) pictures looked at; \(tail)" + (problems > 0 ? "; \(problems) could not be read or marked." : ".")
    }
}

extension BrowserPane {
    /// Right-click > Goodbye Drill: the selected pictures go to the Goodbye Drill window.
    @objc func goodbyeDrillSelection(_ sender: Any?) {
        let pics = selectedPictures.map { $0.path }
        guard !pics.isEmpty else { NSSound.beep(); return }
        GoodbyeDrillWindow.show(pictures: pics)
    }
}
