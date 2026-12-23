// GoodbyeTestWindow.swift  (PhotoLab P24, alpha.172 - PLAN.md Decision Log 2026-12-22 "Goodbye Drill v3")
// Faces > Test Goodbye Drill on Finished Jobs: runs the drill, as it is set in its window, over jobs whose selects
// are known, and says how many of them it would have thrown out - a proven mistake each, with nobody labelling
// anything - and how many of the marked bad shots it finds. Nothing is marked, moved or written to a picture.
// A job is a folder with everything that was shot and a folder with the selects, on a drive or in Elvis
// (there Elvis's 1600 px previews are read, never an original). Selects are found again by the camera's number
// in their name, and by the capture time where a number comes twice (Core/GoodbyeTest.swift).
// alpha.173 (user): a starred raw is known good like a select, any star (xmp:Rating with its sidecar on a drive,
// Elvis's Rating in Elvis); so a job tested without a selects folder still says something.
// Known bad and good shots: the Teach marks, and three colour classes in the raws (drives) chosen here.
// "Training" jobs also give their known faces to the examples; "Exam" jobs never do.
// The reading is kept while PhotoLab runs: a second run with other settings takes seconds.

import AppKit

struct GoodbyeJob: Codable, Equatable {
    var raws: String
    var selects: String
    var exam: Bool

    static func title(_ path: String) -> String {
        if path.isEmpty { return "-" }
        return ElvisCatalog.isElvis(path) ? ElvisCatalog.shared.displayPath(path) : path
    }

    /// The job's name in the list: the folder around "01 Raws".
    var name: String { return Paths.lastComponent(Paths.parent(raws)) }

    /// The jobs in a folder: itself, or its sub-folders that hold raws and selects.
    static func find(in folder: String) -> [GoodbyeJob] {
        func job(_ dir: String) -> GoodbyeJob? {
            let names = DirectoryReader.read(dir, includeHidden: false, isCancelled: { false }).entries.filter { $0.kind == .directory }
            guard let r = names.first(where: { ["01 raws", "raws"].contains($0.name.lowercased()) }) else { return nil }
            let s = names.first { ["02 selects", "selects"].contains($0.name.lowercased()) }
            return GoodbyeJob(raws: r.path, selects: s?.path ?? "", exam: false)
        }
        if let one = job(folder) { return [one] }
        return DirectoryReader.read(folder, includeHidden: false, isCancelled: { false }).entries.filter { $0.kind == .directory }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.compactMap { job($0.path) }
    }

    static var saved: [GoodbyeJob] {
        get { return UserDefaults.standard.data(forKey: "goodbye.jobs").flatMap { try? JSONDecoder().decode([GoodbyeJob].self, from: $0) } ?? [] }
        set { if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: "goodbye.jobs") } }
    }
}

final class GoodbyeTestWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: GoodbyeTestWindow?

    static func show() {
        let w = current ?? GoodbyeTestWindow()
        current = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    /// Pictures already read (path, size, date, with CLIP or not), for this run of PhotoLab.
    private static let readLock = NSLock()
    private static var read: [String: DrillPicture] = [:]

    private struct Miss { let job: Int; let path: String; let why: String }

    private var jobs: [GoodbyeJob] = GoodbyeJob.saved { didSet { GoodbyeJob.saved = jobs } }
    private var misses: [Miss] = []
    private var running = false
    private let stopFlag = AtomicInt()

    private let rawsField = FaceDropField()
    private let selectsField = FaceDropField()
    private let jobTable = NSTableView()
    private let missTable = NSTableView()
    private let report = NSTextView()
    private let classPopups = [NSPopUpButton(), NSPopUpButton(), NSPopUpButton()]
    private let keep = NSButton(checkboxWithTitle: "Keep the known faces of training jobs as examples", target: nil, action: nil)
    private let runButton = NSButton(title: "Run Test", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let copyButton = NSButton(title: "Copy Report", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let info = NSTextField(labelWithString: "")

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Test Goodbye Drill on Finished Jobs"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 780, height: 560)
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabGoodbyeTest") { w.center() }
        w.setFrameAutosaveName("PhotoLabGoodbyeTest")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Layout

    private func row(_ v: [NSView]) -> NSStackView {
        let r = NSStackView(views: v)
        r.orientation = .horizontal
        r.spacing = 6
        r.alignment = .centerY
        return r
    }

    private func button(_ t: String, _ s: Selector, tag: Int = 0) -> NSButton {
        let b = NSButton(title: t, target: self, action: s)
        b.bezelStyle = .rounded
        b.tag = tag
        return b
    }

    private func scroll(_ t: NSTableView, _ columns: [(String, String, CGFloat)]) -> NSScrollView {
        for (id, title, width) in columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = width
            t.addTableColumn(c)
        }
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
        func label(_ t: String, _ width: CGFloat = 0) -> NSTextField {
            let l = NSTextField(labelWithString: t)
            if width > 0 { l.widthAnchor.constraint(equalToConstant: width).isActive = true }
            return l
        }
        rawsField.placeholderString = "Everything that was shot (01 Raws)"
        selectsField.placeholderString = "The selects (02 Selects) - may be empty: starred raws count as good too"
        for f in [rawsField, selectsField] { f.setContentHuggingPriority(.defaultLow, for: .horizontal) }
        let frontTip = "Takes the folder shown in the front window - also an Elvis folder or collection."
        let front = [button("Front Window", #selector(fromFront(_:)), tag: 0), button("Front Window", #selector(fromFront(_:)), tag: 1)]
        for b in front { b.toolTip = frontTip }
        let addFolder = button("Add Folder of Jobs\u{2026}", #selector(addFolder(_:)))
        addFolder.toolTip = "A folder of jobs on a drive: every sub-folder with \"01 Raws\" and \"02 Selects\" is added."
        jobTable.allowsMultipleSelection = true
        jobTable.toolTip = "Training: its known faces are kept as examples. Exam: never learned from, only tested on. Select jobs and press Training / Exam to change it."
        let titles = ["None"] + Prefs.colorClassNames.enumerated().map { "\($0.offset + 1): \($0.element)" }
        for (i, p) in classPopups.enumerated() {
            p.addItems(withTitles: titles)
            p.selectItem(at: max(0, min(titles.count - 1, UserDefaults.standard.integer(forKey: "goodbye.class\(i)"))))
            p.toolTip = "Raws on a drive with this colour class. Marks made with Teach Goodbye Drill count too, here and in Elvis."
        }
        keep.state = UserDefaults.standard.object(forKey: "goodbye.keepFaces") as? Bool ?? true ? .on : .off
        keep.toolTip = "The speaker's face of each select, starred raw and marked picture is saved in PhotoLab's own folder, for the training to come. Exam jobs are left out."
        for (b, s) in [(runButton, #selector(run(_:))), (stopButton, #selector(stop(_:))), (copyButton, #selector(copyReport(_:)))] {
            b.target = self; b.action = s; b.bezelStyle = .rounded
        }
        stopButton.isEnabled = false
        copyButton.isEnabled = false
        progress.isIndeterminate = false
        info.textColor = NSColor.secondaryLabelColor
        info.lineBreakMode = .byTruncatingMiddle
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        info.stringValue = "Tests the drill as it is set in the Goodbye Drill window. Nothing is marked or changed."

        let jobScroll = scroll(jobTable, [("job", "Job", 170), ("raws", "Raws", 290), ("selects", "Selects", 290), ("use", "Use for", 100)])
        let missScroll = scroll(missTable, [("picture", "Good shots it would mark", 170), ("why", "Why", 180)])
        missTable.target = self
        missTable.doubleAction = #selector(reveal(_:))
        missTable.toolTip = "Double-click: show the picture in its folder."
        report.frame = NSRect(x: 0, y: 0, width: 560, height: 300)
        report.isEditable = false
        report.textColor = NSColor.textColor
        report.font = NSFont.userFixedPitchFont(ofSize: 11)
        report.isVerticallyResizable = true
        report.isHorizontallyResizable = true
        report.autoresizingMask = [.width]
        report.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        report.textContainer?.widthTracksTextView = false
        report.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let reportScroll = NSScrollView()
        reportScroll.documentView = report
        reportScroll.hasVerticalScroller = true
        reportScroll.hasHorizontalScroller = true
        reportScroll.borderType = .bezelBorder

        let rows: [NSView] = [
            row([label("Raws:", 50), rawsField, button("On a Drive\u{2026}", #selector(chooseDrive(_:)), tag: 0), button("In Elvis\u{2026}", #selector(chooseElvis(_:)), tag: 0), front[0]]),
            row([label("Selects:", 50), selectsField, button("On a Drive\u{2026}", #selector(chooseDrive(_:)), tag: 1), button("In Elvis\u{2026}", #selector(chooseElvis(_:)), tag: 1), front[1]]),
            row([button("Add Job", #selector(addJob(_:))), addFolder, NSView(), button("Training / Exam", #selector(toggleExam(_:))), button("Remove", #selector(removeJobs(_:)))]),
        ]
        let marks: [NSView] = [
            row([label("Marked in the raws as  bad eyes:"), classPopups[0], label("bad face:"), classPopups[1], label("good:"), classPopups[2], NSView()]),
            row([keep, NSView(), copyButton, stopButton, runButton]),
        ]
        let top = NSStackView(views: rows), mid = NSStackView(views: marks)
        for (st, r) in [(top, rows), (mid, marks)] {
            st.orientation = .vertical
            st.alignment = .leading
            st.spacing = 6
            for v in r { v.leadingAnchor.constraint(equalTo: st.leadingAnchor).isActive = true; v.trailingAnchor.constraint(equalTo: st.trailingAnchor).isActive = true }
        }
        for v in [top, jobScroll, mid, reportScroll, missScroll, info, progress] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        var cs: [NSLayoutConstraint] = []
        for v in [top, jobScroll, mid, info, progress] as [NSView] {
            cs.append(v.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 10))
            cs.append(v.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -10))
        }
        cs += [
            top.topAnchor.constraint(equalTo: c.topAnchor, constant: 10),
            jobScroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            jobScroll.heightAnchor.constraint(equalToConstant: 140),
            mid.topAnchor.constraint(equalTo: jobScroll.bottomAnchor, constant: 8),
            reportScroll.topAnchor.constraint(equalTo: mid.bottomAnchor, constant: 8),
            reportScroll.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 10),
            missScroll.topAnchor.constraint(equalTo: reportScroll.topAnchor),
            missScroll.leadingAnchor.constraint(equalTo: reportScroll.trailingAnchor, constant: 8),
            missScroll.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -10),
            missScroll.widthAnchor.constraint(equalTo: c.widthAnchor, multiplier: 0.36),
            missScroll.bottomAnchor.constraint(equalTo: reportScroll.bottomAnchor),
            info.topAnchor.constraint(equalTo: reportScroll.bottomAnchor, constant: 6),
            progress.topAnchor.constraint(equalTo: info.bottomAnchor, constant: 4),
            progress.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -8),
        ]
        NSLayoutConstraint.activate(cs)
    }

    // MARK: Jobs

    private func field(_ tag: Int) -> NSTextField { return tag == 0 ? rawsField : selectsField }

    @objc private func chooseDrive(_ sender: NSButton) {
        let f = field(sender.tag)
        FolderChooser.begin(FolderChooser.folderOptions(sender.tag == 0 ? "Everything That Was Shot" : "The Selects", start: f.stringValue)) { r in
            if let p = r.first { f.stringValue = p }
        }
    }

    @objc private func chooseElvis(_ sender: NSButton) {
        let f = field(sender.tag)
        let start = [f.stringValue, rawsField.stringValue].first { ElvisCatalog.isElvis($0) }.map { ElvisCatalog.elvisPath($0) } ?? "/"
        ElvisFolderChooser.choose(title: "Choose a Folder in Elvis",
                                  message: sender.tag == 0 ? "The folder with everything that was shot (sub-folders too)." : "The folder with the selects. For a collection, open it in a window and use Front Window.",
                                  start: start) { p in
            if let p = p { f.stringValue = ElvisCatalog.virtualPath(p) }
            self.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func fromFront(_ sender: NSButton) {
        guard let p = Faces.frontPane?.currentPath, !ArchiveCatalog.isArchive(p) else { NSSound.beep(); return }
        field(sender.tag).stringValue = p
    }

    @objc private func addJob(_ sender: Any?) {
        let r = rawsField.stringValue.trimmingCharacters(in: .whitespaces), s = selectsField.stringValue.trimmingCharacters(in: .whitespaces)
        guard r.hasPrefix("/") else { FaceWindow.alert("Choose the raws first", "The folder with everything that was shot, on a drive or in Elvis."); return }
        guard r != ElvisCatalog.root, s != ElvisCatalog.root, r != "/" else { FaceWindow.alert("That is too much", "Choose one job's folder."); return }
        guard r != s else { FaceWindow.alert("The same folder twice", "The raws and the selects must be two folders."); return }
        guard !running else { NSSound.beep(); return }
        jobs.removeAll { $0.raws == r }
        jobs.append(GoodbyeJob(raws: r, selects: s, exam: false))
        rawsField.stringValue = ""
        selectsField.stringValue = ""
        jobTable.reloadData()
    }

    @objc private func addFolder(_ sender: Any?) {
        guard !running else { NSSound.beep(); return }
        FolderChooser.begin(FolderChooser.folderOptions("A Folder of Jobs", message: "Every sub-folder with \"01 Raws\" and \"02 Selects\" is added.")) { r in
            guard let p = r.first else { return }
            self.info.stringValue = "Looking for jobs\u{2026}"
            DispatchQueue.global(qos: .userInitiated).async {
                let found = GoodbyeJob.find(in: p)
                DispatchQueue.main.async {
                    guard !self.running else { return }
                    let new = found.filter { j in !self.jobs.contains { $0.raws == j.raws } }
                    self.jobs += new
                    self.jobTable.reloadData()
                    self.info.stringValue = found.isEmpty ? "No folder there has a \"01 Raws\"." : "\(new.count) job\(new.count == 1 ? "" : "s") added."
                }
            }
        }
    }

    @objc private func toggleExam(_ sender: Any?) {
        let rows = jobTable.selectedRowIndexes.filter { $0 < jobs.count }
        guard !rows.isEmpty, !running else { NSSound.beep(); return }
        var j = jobs
        let exam = !j[rows[0]].exam
        for i in rows { j[i].exam = exam }
        jobs = j
        jobTable.reloadData()
        jobTable.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
        guard exam else { return }
        // An exam nobody has seen: what was already learned from these jobs goes (marks made by hand stay known
        // to the test, and a training leaves out every job marked Exam).
        let dirs = rows.map { j[$0].raws }
        GoodbyeExampleStore.queue.async {
            let old = GoodbyeExampleStore.all().filter { e in GoodbyeExample.rank(e.source) < 3 && dirs.contains(e.job) }
            if !old.isEmpty { _ = GoodbyeExampleStore.remove(keys: Set(old.map { $0.key })) }
        }
    }

    @objc private func removeJobs(_ sender: Any?) {
        guard !running, !jobTable.selectedRowIndexes.isEmpty else { NSSound.beep(); return }
        jobs = jobs.enumerated().filter { !jobTable.selectedRowIndexes.contains($0.offset) }.map { $0.element }
        jobTable.reloadData()
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { return tableView === jobTable ? jobs.count : misses.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn?.identifier.rawValue ?? ""
        var text = "", tip = ""
        if tableView === jobTable {
            guard row < jobs.count else { return nil }
            let j = jobs[row]
            switch id {
            case "job": text = "\(row + 1)  " + j.name; tip = j.name
            case "raws": text = GoodbyeJob.title(j.raws); tip = text
            case "selects": text = GoodbyeJob.title(j.selects); tip = text
            default: text = j.exam ? "Exam" : "Training"
            }
        } else {
            guard row < misses.count else { return nil }
            let m = misses[row]
            text = id == "picture" ? Paths.lastComponent(m.path) : m.why
            tip = "Job \(m.job + 1): \(GoodbyeJob.title(m.path))\n\(m.why)"
        }
        let tf = NSTextField(labelWithString: text)
        tf.lineBreakMode = .byTruncatingMiddle
        tf.toolTip = tip
        return tf
    }

    @objc private func reveal(_ sender: Any?) {
        let r = missTable.clickedRow
        guard r >= 0, r < misses.count else { return }
        let p = misses[r].path
        if let pane = Faces.frontPane { pane.navigate(to: Paths.parent(p), select: [Paths.lastComponent(p)]); pane.view.window?.makeKeyAndOrderFront(nil) }
        else { PhotoLabReveal.show(p) }
    }

    @objc private func copyReport(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.string, forType: .string)
        info.stringValue = "The report is on the clipboard."
    }

    // MARK: The run

    private struct Options {
        let settings: GoodbyeSettings
        let training: GoodbyeTraining?
        let clip: Bool
        let classes: [Int]
        let keep: Bool
    }

    @objc private func stop(_ sender: Any?) {
        stopFlag.value = 1
        stopButton.isEnabled = false
        info.stringValue = "Stopping\u{2026}"
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if running { stopFlag.value = 1 }
        return true
    }

    func windowWillClose(_ notification: Notification) { GoodbyeTestWindow.current = nil }

    @objc private func run(_ sender: Any?) {
        guard !running else { return }
        if jobs.isEmpty {
            if rawsField.stringValue.isEmpty { FaceWindow.alert("Add a job first", "Choose its raws and its selects, then Add Job. Or Add Folder of Jobs."); return }
            addJob(nil)
            if jobs.isEmpty { return }
        }
        let s = GoodbyeDrillWindow.currentSettings
        let training = s.training.flatMap { TrainingStore.named($0) }
        let classes = classPopups.map { $0.indexOfSelectedItem }
        let used = classes.filter { $0 > 0 }
        guard Set(used).count == used.count else { FaceWindow.alert("One colour class twice", "Bad eyes, bad face and good need three different colour classes."); return }
        for (i, c) in classes.enumerated() { UserDefaults.standard.set(c, forKey: "goodbye.class\(i)") }
        UserDefaults.standard.set(keep.state == .on, forKey: "goodbye.keepFaces")
        let clip = (s.unusual || training != nil) && ClipEngine.modelPath(faceModels: Faces.shared.modelsDir) != nil
        let o = Options(settings: s, training: training, clip: clip, classes: classes, keep: keep.state == .on)
        let list = jobs
        let begin = {
            self.running = true
            self.stopFlag.value = 0
            self.runButton.isEnabled = false
            self.stopButton.isEnabled = true
            self.copyButton.isEnabled = false
            self.misses = []
            self.missTable.reloadData()
            self.report.string = ""
            self.progress.doubleValue = 0
            DispatchQueue.global(qos: .userInitiated).async { self.work(list, o) }
        }
        if list.contains(where: { ElvisCatalog.isElvis($0.raws) || ElvisCatalog.isElvis($0.selects) }) {
            Elvis.whenLoggedIn { ok in if ok { begin() } else { self.info.stringValue = "Not logged in to Elvis: nothing tested." } }
        } else {
            begin()
        }
    }

    private struct Listed {
        var groups: [FaceGroup] = []
        var entries: [String: FileEntry] = [:]
        var captured: [String: Double] = [:]
        var stars: [String: Int] = [:]
        var problem: String?
    }

    /// Every picture below a folder, on a drive or in Elvis; one group per RAW + JPEG.
    private func list(_ folder: String, stop: () -> Bool) -> Listed {
        var out = Listed()
        guard !folder.isEmpty else { return out }
        var listing: [String: [FileEntry]] = [:]
        if ElvisCatalog.isElvis(folder) {
            let b = ElvisCatalog.shared.allBelow(folder, isCancelled: stop)
            out.captured = b.captured
            out.stars = b.stars
            out.problem = b.problem
            for e in b.entries { listing[Paths.parent(e.path), default: []].append(e) }
        } else {
            listing = FolderTreeWatch(root: folder).scan(stop: stop)
            if listing.isEmpty { out.problem = "The folder can't be read." }
        }
        for es in listing.values { for e in es { out.entries[e.path] = e } }
        out.groups = FaceWalk.groups(listing: listing, isRaw: { PhotoFormats.isRaw($0) }, isImage: { PhotoFormats.isImage($0) },
                                     isSidecar: { PhotoFormats.isSidecar($0) })
        return out
    }

    private func shot(_ g: FaceGroup, _ l: Listed, readTime: Bool = false) -> ShotNumber.Shot {
        let known = { (n: String) in PhotoFormats.isImage(n) || PhotoFormats.isSidecar(n) }
        var t = l.captured[g.primary]
        if t == nil && readTime && !ElvisCatalog.isElvis(g.primary) {
            t = ShotNumber.seconds(exif: PhotoFactsReader.readNative(path: g.primary).facts.dateTaken)
        }
        return ShotNumber.Shot(FaceWalk.baseName(Paths.lastComponent(g.primary), known: known), t)
    }

    private func say(_ t: String) { DispatchQueue.main.async { if self.running { self.info.stringValue = t } } }

    /// Off the main thread.
    private func work(_ list: [GoodbyeJob], _ o: Options) {
        let awake = Power.keepAwake("PhotoLab Goodbye Drill test")
        defer { Power.release(awake) }
        let stop = { self.stopFlag.value != 0 }
        var tested: [GoodbyeTestJob] = []
        var notes: [String] = []
        var fatal: String?
        var keptFaces = 0
        everyJob: for (n, job) in list.enumerated() {
            if stop() { break }
            let head = "Job \(n + 1) of \(list.count): "
            say(head + "listing\u{2026}")
            var raws = self.list(job.raws, stop: stop)
            let sel = self.list(job.selects, stop: stop)
            // The selects folder inside the raws' (or a whole job as "raws"): its files are not raws.
            if !job.selects.isEmpty { raws.groups = raws.groups.filter { !$0.primary.hasPrefix(job.selects + "/") } }
            for (what, l) in [("raws", raws), ("selects", sel)] { if let p = l.problem { notes.append("JOB \(n + 1) \(what): \(p)") } }
            if stop() { break }

            // Which raws became selects. Capture times are read from files only where a number comes twice.
            var rs = raws.groups.map { shot($0, raws) }
            var ss = sel.groups.map { shot($0, sel) }
            var m = ShotNumber.match(selects: ss, raws: rs)
            if m.unclearSelects > 0 {
                say(head + "same numbers twice, reading capture times\u{2026}")
                for i in m.unclear { rs[i] = shot(raws.groups[i], raws, readTime: true) }
                ss = sel.groups.map { shot($0, sel, readTime: true) }
                m = ShotNumber.match(selects: ss, raws: rs)
            }

            // Stars, and colour classes where three were chosen, from the raws (Elvis gave its ratings with the list).
            var classOf: [String: Int] = [:]
            var unread = 0
            if !ElvisCatalog.isElvis(job.raws) {
                let files = raws.groups.flatMap { $0.members }.compactMap { raws.entries[$0] }.filter { !PhotoFormats.isSidecar($0.name) }
                var i = 0
                while i < files.count && !stop() {
                    say(head + "stars and colour classes, \(i) of \(files.count) files")
                    let part = Array(files[i..<min(i + 100, files.count)])
                    let got = PhotoFactsStore.shared.readHere(part, timeout: 300)
                    unread += part.count - got.count
                    for (p, f) in got {
                        if let c = f.shownColorClass, c > 0 { classOf[p] = c }
                        if let r = f.rating, r != 0 { raws.stars[p] = r }
                    }
                    i += 100
                }
            }

            if unread > 0 { notes.append("JOB \(n + 1): stars of \(unread) files could not be read") }
            var badButPicked = 0

            var t = GoodbyeTestJob()
            t.selects = sel.groups.count
            t.notFound = m.notFound
            t.unclear = m.unclearSelects
            var new: [(example: GoodbyeExample, jpeg: Data)] = []
            for (i, g) in raws.groups.enumerated() {
                if stop() { break }
                if i % 5 == 0 {
                    say(head + "\(i) of \(raws.groups.count) pictures")
                    let done = Double(n) + Double(i) / Double(max(1, raws.groups.count))
                    DispatchQueue.main.async { self.progress.maxValue = Double(list.count); self.progress.doubleValue = done }
                }
                var marked: GoodbyeVerdict?
                var source = "select"
                let hand = GoodbyeExampleStore.example(g.primary).flatMap { GoodbyeExample.rank($0.source) == 3 ? $0.verdict : nil }
                if let h = hand {
                    marked = h
                    source = "teach"
                } else if let c = g.members.compactMap({ classOf[$0] }).first, let k = o.classes.firstIndex(of: c) {
                    marked = [.badEyes, .badFace, .good][k]
                    source = "class"
                }
                let selected = m.selected.contains(i)
                let stars = g.members.compactMap { raws.stars[$0] }.max() ?? 0
                let truth = GoodbyeTestJob.truth(marked: marked, selected: selected, stars: stars)
                if marked == nil && !selected && stars > 0 { source = "star" }
                if let t = truth, !t.isGood, selected || stars > 0 { badButPicked += 1 }

                let size = raws.entries[g.primary]
                let key = "\(g.primary)|\(size?.size ?? 0)|\(size?.modified ?? 0)|\(o.clip)"
                var res: FaceResult?
                GoodbyeTestWindow.readLock.lock()
                let known = GoodbyeTestWindow.read[key]
                GoodbyeTestWindow.readLock.unlock()
                var pic: DrillPicture?
                if let k = known {
                    pic = k
                } else {
                    let r = autoreleasepool { Faces.shared.analyze(FaceWorkItem(id: 0, path: g.primary, screen: false), clip: o.clip) }
                    if r.engineMissing { fatal = r.error ?? "The face engine could not start."; break everyJob }
                    res = r
                    if r.error == nil, !GoodbyeExampleStore.tooSmall(g.primary, r) {
                        pic = DrillPicture(path: g.primary, members: g.members, faces: r.faces.map { $0.drill(pictureWidth: r.picture?.width ?? 1) },
                                           meanLuma: r.meanLuma, burnt: r.burnt)
                        GoodbyeTestWindow.readLock.lock()
                        GoodbyeTestWindow.read[key] = pic
                        GoodbyeTestWindow.readLock.unlock()
                    }
                    // A picture that did not come (a share or Elvis busy) is not remembered: the next run asks again.
                }
                guard let p = pic else { t.unreadable += 1; continue }
                t.pictures.append(p)
                t.truth.append(truth)

                if o.keep, !job.exam, source != "teach", let tr = truth {
                    let v: GoodbyeVerdict = tr == .badEyes ? .badEyes : (tr == .badFace ? .badFace : .good)
                    let have = GoodbyeExampleStore.example(g.primary)
                    if have == nil || (have!.verdict != v && GoodbyeExample.rank(source) >= GoodbyeExample.rank(have!.source)) {
                        let made = autoreleasepool { () -> (example: GoodbyeExample, jpeg: Data)? in
                            let r = res ?? Faces.shared.analyze(FaceWorkItem(id: 0, path: g.primary, screen: false))
                            return GoodbyeExampleStore.tooSmall(g.primary, r) ? nil : GoodbyeExampleStore.make(g.primary, r, v, source: source, job: job.raws)
                        }
                        if let e = made { new.append(e); keptFaces += 1 }
                        if new.count >= 20 { if !GoodbyeExampleStore.add(new) { notes.append("Some faces could not be saved.") }; new = [] }
                    }
                }
            }
            if !GoodbyeExampleStore.add(new) { notes.append("Some faces could not be saved.") }
            if badButPicked > 0 { notes.append("JOB \(n + 1): \(badButPicked) marked bad although selected or starred (counted as bad)") }
            if raws.groups.isEmpty { notes.append("JOB \(n + 1): no pictures found in the raws") }
            tested.append(t)
        }
        let stopped = stop()
        var text = "", found: [Miss] = []
        if tested.contains(where: { !$0.pictures.isEmpty }) {
            say("Working out the report\u{2026}")
            text = GoodbyeTest.report(tested, settings: o.settings, training: o.training, version: App.version)
            for w in GoodbyeTest.mistakes(tested, settings: o.settings, training: o.training) {
                found.append(Miss(job: w.job, path: tested[w.job].pictures[w.picture].path, why: w.why.joined(separator: "; ")))
            }
        }
        if stopped { text += "STOPPED EARLY: only what was read until then.\n" }
        for x in notes { text += x + "\n" }
        if let f = fatal { text += f + "\n" }
        let pics = tested.reduce(0) { $0 + $1.pictures.count }
        App.log.info("GOODBYE test: \(tested.count) job(s), \(pics) pictures, \(found.count) known good marked, \(keptFaces) faces kept, stopped \(stopped)")
        DispatchQueue.main.async {
            self.running = false
            self.runButton.isEnabled = true
            self.stopButton.isEnabled = false
            self.copyButton.isEnabled = !text.isEmpty
            self.report.string = text
            self.misses = found
            self.missTable.reloadData()
            self.progress.doubleValue = self.progress.maxValue
            var said = stopped ? "Stopped." : "Done."
            if keptFaces > 0 { said += " \(keptFaces) faces kept as examples. In all: " + GoodbyeExample.summary(GoodbyeExampleStore.all()) + "." }
            if let f = fatal { said = f }
            self.info.stringValue = said
        }
    }
}
