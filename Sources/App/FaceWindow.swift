// FaceWindow.swift  (PhotoLab P22, PLAN.md section 8)
// The Faces window: the lab's face tool window (ft_gui_2.py FaceWindow), column for column:
//   left   Select Area, Fullscreen, the picture with the faces marked, Clear
//   middle the faces found (picture and name; Delete takes a face off the list, Cmd-C copies names)
//   right  the name (editable), + (store the face for that name), the distance bar, the closest
//          people ("0.42: Name", a click puts the name in the field), Save Grabs (Cmd-S)
// New in PhotoLab: when several pictures are analysed (Identify Faces in Selected Pictures, or
// several dropped), a filmstrip under the three columns, one cell per picture: a spinner while it
// waits or is analysed, then its thumbnail; a click shows that picture's analysis (a waiting one is
// moved to the front of the queue). Stop takes everything still waiting off the queue; closing the
// window stops it too. One picture is analysed at a time, off the main thread.

import AppKit
import ImageIO

final class FaceJob {
    enum State { case queued, working, done, failed, stopped }
    let id: Int
    let path: String?            // nil: a screen grab (its file is gone once read)
    let title: String
    var state: State = .queued
    var error = ""
    var thumb: CGImage?
    var thumbAsked = false
    var picture: CGImage?
    var picW = 0, picH = 0
    var full: CGImage?
    var faces: [IdentifiedFace] = []

    init(id: Int, path: String?, title: String) {
        self.id = id
        self.path = path
        self.title = title
    }
}

final class FaceWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSSplitViewDelegate {
    private static var instance: FaceWindow?
    static var shared: FaceWindow {
        if let w = instance { return w }
        let w = FaceWindow()
        instance = w
        return w
    }
    static var existing: FaceWindow? { return instance }

    static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    // State (main thread)
    private var jobs: [FaceJob] = []
    private var byID: [Int: FaceJob] = [:]
    private var shown: FaceJob?
    private var nextID = 1
    private let work = FaceWorkList()
    private var recentPictures: [Int] = []           // jobs whose picture is kept (the last few shown)
    private let thumbQueue = DispatchQueue(label: "photolab.faces.thumbs", qos: .utility)
    private var spinTimer: Timer?
    private var engineAlertShown = false

    // Views
    private let split = NSSplitView()
    private let imageView = MarkedImageView()
    private let facesTable = FacesTable()
    private let placeholder = NSTextField(labelWithString: "")
    private let nameField = NSTextField()
    private var nameCompletion: NameCompletion?
    private let addButton = NSButton(title: "+", target: nil, action: nil)
    private let thermometer = DistanceBar()
    private let matchesTable = NSTableView()
    private let saveButton = NSButton(title: "Save Grabs", target: nil, action: nil)
    private let bottom = NSView()
    private var bottomHeight: NSLayoutConstraint!
    private let strip = FilmstripView()
    private let stripScroll = NSScrollView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private static let stripHeight: CGFloat = 112

    init() {
        let w = FaceNSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 350),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Faces"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 520, height: 280)
        super.init(window: w)
        w.delegate = self
        w.onSave = { [weak self] in self?.saveGrabs(nil) }
        build()
        if !w.setFrameUsingName("PhotoLabFaceWindow") { w.center() }
        w.setFrameAutosaveName("PhotoLabFaceWindow")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Building

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func column(_ views: [NSView], grow: NSView, left: CGFloat, right: CGFloat) -> NSView {
        let pane = NSView()
        var prev: NSView?
        for v in views {
            v.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(v)
            v.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: left).isActive = true
            v.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -right).isActive = true
            v.topAnchor.constraint(equalTo: prev?.bottomAnchor ?? pane.topAnchor, constant: 5).isActive = true
            if v !== grow { v.setContentHuggingPriority(.required, for: .vertical) }
            prev = v
        }
        prev?.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -5).isActive = true
        grow.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        grow.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
        return pane
    }

    private func tableScroll(_ t: NSTableView, rowHeight: CGFloat) -> NSScrollView {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.resizingMask = .autoresizingMask
        t.addTableColumn(col)
        t.headerView = nil
        t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        t.rowHeight = rowHeight
        t.dataSource = self
        t.delegate = self
        let sc = NSScrollView()
        sc.documentView = t
        sc.hasVerticalScroller = true
        sc.borderType = .bezelBorder
        return sc
    }

    private func build() {
        guard let w = window else { return }
        let content = FaceDropView()
        content.onDrop = { [weak self] paths in self?.analyze(paths: paths) }
        w.contentView = content

        // Left: Select Area, Fullscreen, the picture, Clear.
        imageView.onClick = { [weak self] in self?.showLarge() }
        let left = column([button("Select Area", #selector(selectArea(_:))), button("Fullscreen", #selector(fullScreen(_:))),
                           imageView, button("Clear", #selector(clear(_:)))], grow: imageView, left: 5, right: 0)

        // Middle: the faces.
        let facesScroll = tableScroll(facesTable, rowHeight: 64)
        facesTable.allowsMultipleSelection = true
        facesTable.usesAlternatingRowBackgroundColors = true
        facesTable.onDelete = { [weak self] in self?.removeSelectedFaces() }
        facesTable.onCopy = { [weak self] in self?.copyNames() }
        let mid = column([facesScroll], grow: facesScroll, left: 0, right: 0)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.textColor = NSColor.secondaryLabelColor
        placeholder.alignment = .center
        placeholder.lineBreakMode = .byWordWrapping
        placeholder.maximumNumberOfLines = 6
        mid.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.centerYAnchor.constraint(equalTo: facesScroll.centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: facesScroll.leadingAnchor, constant: 8),
            placeholder.trailingAnchor.constraint(equalTo: facesScroll.trailingAnchor, constant: -8),
        ])

        // Right: name, +, distance bar, closest people, Save Grabs.
        nameField.placeholderString = "Name"
        nameCompletion = NameCompletion(nameField)
        nameCompletion?.onReturn = { [weak self] in self?.addFace(nil) }
        (nameField.cell as? NSTextFieldCell)?.isScrollable = true
        addButton.target = self
        addButton.action = #selector(addFace(_:))
        addButton.bezelStyle = .rounded
        thermometer.heightAnchor.constraint(equalToConstant: 10).isActive = true
        let matchesScroll = tableScroll(matchesTable, rowHeight: 18)
        matchesTable.target = self
        matchesTable.action = #selector(matchClicked(_:))
        saveButton.target = self
        saveButton.action = #selector(saveGrabs(_:))
        saveButton.bezelStyle = .rounded
        let right = column([nameField, addButton, thermometer, matchesScroll, saveButton], grow: matchesScroll, left: 0, right: 5)

        split.isVertical = true
        split.dividerStyle = .thin
        for p in [left, mid, right] { split.addSubview(p) }
        split.translatesAutoresizingMaskIntoConstraints = false

        // Bottom: the filmstrip (several pictures only), the queue's count and Stop.
        stripScroll.documentView = strip
        stripScroll.hasHorizontalScroller = true
        stripScroll.hasVerticalScroller = false
        stripScroll.borderType = .bezelBorder
        stripScroll.drawsBackground = true
        strip.onSelect = { [weak self] id in self?.select(id: id) }
        strip.thumbNeeded = { [weak self] job in self?.loadThumb(job) }
        statusLabel.textColor = NSColor.secondaryLabelColor
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        stopButton.bezelStyle = .rounded
        stopButton.controlSize = .small
        for v in [stripScroll, statusLabel, stopButton] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; bottom.addSubview(v) }
        bottom.translatesAutoresizingMaskIntoConstraints = false
        bottom.isHidden = true
        for v in [split, bottom] as [NSView] { content.addSubview(v) }
        bottomHeight = bottom.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: content.topAnchor), split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor), split.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor), bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor), bottomHeight,
            stripScroll.topAnchor.constraint(equalTo: bottom.topAnchor, constant: 2),
            stripScroll.leadingAnchor.constraint(equalTo: bottom.leadingAnchor, constant: 5),
            stripScroll.trailingAnchor.constraint(equalTo: bottom.trailingAnchor, constant: -5),
            stripScroll.heightAnchor.constraint(equalToConstant: FilmstripView.cellHeight + 18),
            stopButton.topAnchor.constraint(equalTo: stripScroll.bottomAnchor, constant: 4),
            stopButton.trailingAnchor.constraint(equalTo: bottom.trailingAnchor, constant: -5),
            statusLabel.centerYAnchor.constraint(equalTo: stopButton.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: bottom.leadingAnchor, constant: 7),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: stopButton.leadingAnchor, constant: -8),
        ])
        split.delegate = self
        showFace()
    }

    // MARK: Showing

    /// Front, also when PhotoLab is in the background (a screen grab from another app).
    func present() {
        showWindow(nil)
        window?.orderFrontRegardless()
        window?.contentView?.layoutSubtreeIfNeeded()
        layoutColumns()
    }

    /// The columns' shares of the width (equal thirds until the user drags a divider; kept between launches).
    private var columnShares: [CGFloat] {
        get {
            let a = (UserDefaults.standard.array(forKey: "faces.columnShares") as? [Double]) ?? []
            guard a.count == 3, a.allSatisfy({ $0 > 0.1 }), abs(a.reduce(0, +) - 1) < 0.01 else { return [1 / 3.0, 1 / 3.0, 1 / 3.0] }
            return a.map { CGFloat($0) }
        }
        set { UserDefaults.standard.set(newValue.map { Double($0) }, forKey: "faces.columnShares") }
    }
    private var layingOut = false

    /// Sets the three columns' frames from their shares (NSSplitView's own resizing gave the middle one everything).
    private func layoutColumns() {
        let views = split.subviews
        guard views.count == 3 else { return }
        let t = split.dividerThickness, h = split.bounds.height
        let room = max(0, split.bounds.width - 2 * t)
        guard room > 0 else { return }
        let sh = columnShares
        var w = sh.map { max(140, ($0 * room).rounded()) }
        w[2] = max(0, room - w[0] - w[1])
        layingOut = true
        var x: CGFloat = 0
        for (i, v) in views.enumerated() {
            v.frame = NSRect(x: x, y: 0, width: w[i], height: h)
            x += w[i] + t
        }
        layingOut = false
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layoutColumns()
    }

    /// A divider dragged by the user: the new shares are kept.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !layingOut, split.subviews.count == 3, NSEvent.pressedMouseButtons & 1 == 1 else { return }
        let room = split.subviews.reduce(0) { $0 + $1.frame.width }
        guard room > 0 else { return }
        columnShares = split.subviews.map { $0.frame.width / room }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let before = dividerIndex == 0 ? 0 : splitView.subviews[0].frame.maxX + splitView.dividerThickness
        return before + 140
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let after = dividerIndex == 0 ? splitView.subviews[1].frame.maxX : splitView.bounds.width
        return after - 140 - splitView.dividerThickness
    }

    private func setFilmstrip(_ on: Bool) {
        guard on == bottom.isHidden, let w = window else { return }
        bottom.isHidden = !on
        bottomHeight.constant = on ? FaceWindow.stripHeight : 0
        // The three columns keep their size: the window grows (or shrinks) by the strip.
        var f = w.frame
        let dh = on ? FaceWindow.stripHeight : -FaceWindow.stripHeight
        f.size.height += dh
        f.origin.y -= dh
        if let vis = w.screen?.visibleFrame, f.minY < vis.minY { f.origin.y = vis.minY; f.size.height = min(f.size.height, vis.height) }
        w.setFrame(f, display: true)
    }

    private var multi: Bool { return jobs.count > 1 }

    private func updateStatus() {
        let done = jobs.filter { $0.state == .done }.count
        let failed = jobs.filter { $0.state == .failed }.count
        let stopped = jobs.filter { $0.state == .stopped }.count
        let waiting = jobs.filter { $0.state == .queued || $0.state == .working }.count
        var t = "\(done) of \(jobs.count) analysed"
        if failed > 0 { t += " \u{00B7} \(failed) could not be read" }
        if stopped > 0 { t += " \u{00B7} \(stopped) stopped" }
        if waiting > 0 { t += " \u{00B7} \(waiting) to go" }
        statusLabel.stringValue = t
        stopButton.isEnabled = waiting > 0
        strip.jobs = jobs
        strip.selectedID = shown?.id
        strip.needsDisplay = true
        let spinning = waiting > 0 && multi
        if spinning && spinTimer == nil {
            let t = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in self?.strip.spin() }
            RunLoop.main.add(t, forMode: .common)
            spinTimer = t
        } else if !spinning {
            spinTimer?.invalidate()
            spinTimer = nil
        }
    }

    private func showFace() {
        let j = shown
        imageView.image = j?.picture ?? (j?.state == .done ? nil : j?.thumb)
        imageView.faces = j?.state == .done ? (j?.faces ?? []) : []
        imageView.selected = []
        facesTable.reloadData()
        switch j?.state {
        case nil: placeholder.stringValue = "Select Area, Fullscreen, or drop a picture here.\n(Faces > Identify Faces in Selected Pictures for pictures in PhotoLab.)"
        case .queued?: placeholder.stringValue = "Waiting in the queue\u{2026}"
        case .working?: placeholder.stringValue = "Detecting faces\u{2026}"
        case .failed?: placeholder.stringValue = j?.error ?? ""
        case .stopped?: placeholder.stringValue = "Stopped before it was analysed."
        case .done?: placeholder.stringValue = (j?.faces.isEmpty ?? true) ? "No faces found." : ""
        }
        placeholder.isHidden = placeholder.stringValue.isEmpty
        window?.title = j.map { "Faces \u{2014} " + $0.title } ?? "Faces"
        if let j = j, j.state == .done, j.picture == nil, let path = j.path { reloadPicture(j, path) }
        faceSelectionChanged()
        updateStatus()
        if let j = j { strip.scrollToJob(j.id) }
    }

    private func select(id: Int) {
        guard let j = byID[id] else { return }
        shown = j
        if j.state == .queued { work.bump(id) }
        showFace()
    }

    /// The picture of a finished job (dropped to save memory): read again.
    private func reloadPicture(_ j: FaceJob, _ path: String) {
        thumbQueue.async {
            let p = FacePixels.picture(file: path)
            DispatchQueue.main.async {
                guard let p = p else { return }
                self.keep(j, p)
                if self.shown === j { self.imageView.image = p }
            }
        }
    }

    /// Pictures are big: kept for the last few jobs only (screen grabs always: no file to read again).
    private func keep(_ j: FaceJob, _ p: CGImage) {
        j.picture = p
        recentPictures.removeAll { $0 == j.id }
        recentPictures.append(j.id)
        while recentPictures.count > 6 {
            let old = recentPictures.removeFirst()
            if let o = byID[old], o.path != nil, o !== shown { o.picture = nil }
        }
    }

    private func loadThumb(_ j: FaceJob) {
        guard !j.thumbAsked, let path = j.path else { return }
        j.thumbAsked = true
        if let ns = ThumbnailGrid.cachedThumbnail(for: path), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            j.thumb = cg
            strip.needsDisplay = true
            return
        }
        thumbQueue.async {
            let cg = ImageMeta.thumbnail(path: path, maxPixels: 128)
            DispatchQueue.main.async {
                if j.thumb == nil { j.thumb = cg }
                self.strip.needsDisplay = true
                if self.shown === j && j.picture == nil && j.state != .done { self.imageView.image = cg }
            }
        }
    }

    // MARK: Queue

    /// Analyse these pictures (they replace what the window shows; a queue still running is stopped).
    func analyze(paths: [String]) {
        guard !paths.isEmpty else { return }
        resetJobs()
        let items = paths.map { p -> FaceWorkItem in
            let j = FaceJob(id: nextID, path: p, title: Paths.lastComponent(p))
            nextID += 1
            jobs.append(j)
            byID[j.id] = j
            return FaceWorkItem(id: j.id, path: p, screen: false)
        }
        shown = jobs.first
        setFilmstrip(multi)
        present()
        showFace()
        App.log.info("FACES queue: \(items.count) picture(s)")
        enqueue(items, front: false)
    }

    /// A screen grab: with a filmstrip showing it is added to it (and analysed first), else it replaces.
    func analyzeScreen(_ path: String, title: String = "Screen") {
        if !multi { resetJobs() }
        let j = FaceJob(id: nextID, path: nil, title: title)
        nextID += 1
        jobs.append(j)
        byID[j.id] = j
        shown = j
        setFilmstrip(multi)
        present()
        showFace()
        enqueue([FaceWorkItem(id: j.id, path: path, screen: true)], front: true)
    }

    private func resetJobs() {
        for it in work.stop() where it.screen { App.files.removeOwned(it.path) }
        jobs = []
        byID = [:]
        shown = nil
        recentPictures = []
        nameField.stringValue = ""
    }

    private func enqueue(_ items: [FaceWorkItem], front: Bool) {
        guard work.add(items, front: front) else { return }
        Faces.shared.queue.async { self.runWorker() }
    }

    /// On the faces queue: one picture after the other until the list is empty.
    private func runWorker() {
        while let it = work.next() {
            DispatchQueue.main.async {
                guard let j = self.byID[it.id], j.state == .queued else { return }
                j.state = .working
                if self.shown === j { self.showFace() } else { self.updateStatus() }
            }
            let r = Faces.shared.analyze(it)
            DispatchQueue.main.async { self.finished(it.id, r) }
            if r.engineMissing {
                // Every other picture would fail the same way.
                let rest = work.stop()
                DispatchQueue.main.async {
                    for x in rest { if let j = self.byID[x.id] { j.state = .stopped }; if x.screen { App.files.removeOwned(x.path) } }
                    self.updateStatus()
                    if !self.engineAlertShown {
                        self.engineAlertShown = true
                        FaceWindow.alert("The faces could not be analysed", r.error ?? "")
                        self.engineAlertShown = false
                    }
                }
            }
        }
    }

    private func finished(_ id: Int, _ r: FaceResult) {
        guard let j = byID[id] else { return }            // from a queue replaced since
        if let e = r.error {
            j.state = .failed
            j.error = e
        } else {
            j.state = .done
            j.faces = r.faces
        }
        if let p = r.picture {
            j.picW = p.width
            j.picH = p.height
            keep(j, p)
            if j.thumb == nil { j.thumb = Faces.crop(p, [0, 0, Double(p.width), Double(p.height)], maxSide: 128) }
        }
        j.full = r.full
        if shown === j {
            showFace()
            if !j.faces.isEmpty {
                facesTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                if window?.firstResponder !== strip { window?.makeFirstResponder(facesTable) }
            }
        } else {
            updateStatus()
        }
    }

    @objc private func stop(_ sender: Any?) {
        let rest = work.stop()
        for x in rest {
            byID[x.id]?.state = .stopped
            if x.screen { App.files.removeOwned(x.path) }
        }
        App.log.info("FACES queue stopped: \(rest.count) picture(s) not analysed")
        showFace()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window stops the queue (the results stay until the next analysis).
        if work.waiting > 0 { stop(nil) }
        spinTimer?.invalidate()
        spinTimer = nil
    }

    // MARK: Left column

    @objc private func selectArea(_ sender: Any?) { Faces.shared.capture(full: false) }
    @objc private func fullScreen(_ sender: Any?) { Faces.shared.capture(full: true) }

    @objc private func clear(_ sender: Any?) {
        resetJobs()
        setFilmstrip(false)
        showFace()
    }

    private func showLarge() {
        guard let j = shown, let p = j.picture else { return }
        LargeFacePicture.show(p, faces: j.state == .done ? j.faces : [], title: j.title)
    }

    // MARK: Faces list

    private var faces: [IdentifiedFace] { return shown?.state == .done ? (shown?.faces ?? []) : [] }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === facesTable { return faces.count }
        return currentFace?.match.candidates.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === facesTable {
            let f = faces[row]
            let cell = NSTableCellView()
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyUpOrDown
            if let c = f.crop ?? f.image { iv.image = NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height)) }
            let tf = NSTextField(labelWithString: f.label ?? "")
            tf.lineBreakMode = .byTruncatingTail
            for v in [iv, tf] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 60), iv.heightAnchor.constraint(equalToConstant: 60),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6), tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                tf.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            ])
            cell.imageView = iv
            cell.textField = tf
            var tip = String(format: "detection score: %.2f", f.face.score)
            if let p = f.match.person { tip += String(format: "\nclosest: %@ (%.2f)", p.name, f.match.distance) }
            if let s = f.match.second { tip += String(format: "\nnext: %@ (%.2f)", s.name, f.match.secondDistance) }
            let b = f.face.box.map { Int($0) }
            if b.count == 4 { tip += "\nface: \(b[2] - b[0]) x \(b[3] - b[1]) px" }
            // The face tool's tooltip: gender, age, head pose, eyes.
            if f.face.gender >= 0 { tip += "\ngender: \(f.face.gender == 1 ? "Male" : "Female")\nage: \(f.face.age)" }
            if f.face.pose.count == 3 { tip += "\nhead: " + FaceRules.poseWords(f.face.pose) + String(format: " (%.0f / %.0f / %.0f)", f.face.pose[0], f.face.pose[1], f.face.pose[2]) }
            if let e = f.face.eyes { tip += String(format: "\neyes: %@ - %.3f", e.rawValue, min(f.face.eyeLeft, f.face.eyeRight)) }
            if f.face.eyesInside == false { tip += "\n(the eyes do not fit the face: not named)" }
            cell.toolTip = tip
            return cell
        }
        guard let c = currentFace?.match.candidates, row < c.count else { return nil }
        let tf = NSTextField(labelWithString: String(format: "%.2f: %@", c[row].1, c[row].0.name))
        tf.lineBreakMode = .byTruncatingTail
        tf.textColor = c[row].1 < FaceDB.matchDistance ? NSColor.labelColor : NSColor.secondaryLabelColor
        return tf
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as AnyObject?) === facesTable { faceSelectionChanged() }
    }

    private var currentFace: IdentifiedFace? {
        let rows = facesTable.selectedRowIndexes
        guard rows.count == 1, let r = rows.first, r < faces.count else { return nil }
        return faces[r]
    }

    /// The face tool's face_clicked: one face = its name, distance and closest people; else all cleared.
    private func faceSelectionChanged() {
        let rows = facesTable.selectedRowIndexes
        imageView.selected = Set(rows.map { $0 })
        saveButton.isEnabled = !rows.isEmpty
        saveButton.title = rows.count == 1 ? "Save Grab" : "Save Grabs"
        matchesTable.reloadData()
        guard let f = currentFace else {
            nameField.stringValue = ""
            nameField.isEnabled = false
            addButton.isEnabled = false
            thermometer.distance = nil
            return
        }
        nameField.isEnabled = true
        addButton.isEnabled = true
        nameField.stringValue = f.label ?? ""
        if let n = f.label, let c = f.match.candidates.first(where: { $0.0.name == n }) {
            thermometer.distance = c.1
        } else {
            thermometer.distance = nil
        }
    }

    private func removeSelectedFaces() {
        guard let j = shown, j.state == .done else { return }
        let rows = facesTable.selectedRowIndexes
        j.faces = j.faces.enumerated().filter { !rows.contains($0.offset) }.map { $0.element }
        imageView.faces = j.faces
        facesTable.reloadData()
        faceSelectionChanged()
    }

    private func copyNames() {
        let rows = facesTable.selectedRowIndexes
        let names = faces.enumerated().filter { rows.contains($0.offset) }.compactMap { $0.element.label }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names.joined(separator: ", "), forType: .string)
    }

    // MARK: Right column

    @objc private func matchClicked(_ sender: Any?) {
        let r = matchesTable.clickedRow
        guard let c = currentFace?.match.candidates, r >= 0, r < c.count else { return }
        nameField.stringValue = c[r].0.name
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === nameField && commandSelector == #selector(NSResponder.insertNewline(_:)) {
            addFace(nil)
            return true
        }
        return false
    }

    private func flash(_ text: String) {
        addButton.title = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.addButton.title = "+" }
    }

    /// The face tool's +: the selected face is stored for the name in the field.
    @objc private func addFace(_ sender: Any?) {
        let rows = facesTable.selectedRowIndexes
        guard let j = shown, rows.count == 1, let r = rows.first, r < j.faces.count else { flash("Nothing selected!"); return }
        let n = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { flash("Nothing added!"); return }
        addButton.title = "Adding\u{2026}"
        let f = j.faces[r]
        let src = j.path ?? "screen"
        Faces.shared.queue.async {
            let m = Faces.shared.name(f, as: n, source: src)
            DispatchQueue.main.async {
                guard r < j.faces.count else { return }
                j.faces[r].namedAs = n
                j.faces[r].match = m
                if self.shown === j {
                    self.imageView.faces = j.faces
                    self.facesTable.reloadData(forRowIndexes: IndexSet(integer: r), columnIndexes: IndexSet(integer: 0))
                    self.faceSelectionChanged()
                }
                self.flash("Added")
            }
        }
    }

    /// The face tool's Save Grabs: head-and-shoulders crops of the selected faces at full size, as
    /// "Name.png" ("NNK.png" when unknown) in a folder chosen here; existing files are never replaced.
    @objc func saveGrabs(_ sender: Any?) {
        guard let j = shown, j.state == .done else { NSSound.beep(); return }
        let rows = facesTable.selectedRowIndexes
        let chosen = j.faces.enumerated().filter { rows.contains($0.offset) }.map { $0.element }
        guard !chosen.isEmpty, let win = window else { NSSound.beep(); return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Save Here"
        p.message = "Where the face grabs go"
        p.beginSheetModal(for: win) { resp in
            guard resp == .OK, let dir = p.url?.path else { return }
            let path = j.path, full0 = j.full, picW = j.picW
            Faces.shared.queue.async {
                let full = full0 ?? path.flatMap { FacePixels.picture(file: $0, maxSide: 0) }
                var saved = 0, failed: [String] = []
                if let full = full, picW > 0 {
                    let s = Double(full.width) / Double(picW)
                    _ = App.files.makeDir(App.files.tempDir)
                    for f in chosen {
                        let box = f.face.box.map { Double($0) * s }
                        let r = FaceGrab.rect(box: box, width: full.width, height: full.height)
                        var name = (f.label ?? "NNK").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                        if name.hasPrefix(".") { name = "_" + name }
                        guard let crop = Faces.crop(full, r, maxSide: 0, rect: true), let png = FaceWindow.png(crop) else { failed.append(name); continue }
                        let tmp = Paths.join(App.files.tempDir, "grab-\(UUID().uuidString).png")
                        guard App.files.writeData(png, to: tmp) else { failed.append(name); continue }
                        do { _ = try App.ops.copyVerified(tmp, to: Paths.join(dir, name + ".png")); saved += 1 } catch { failed.append(name) }
                        App.files.removeOwned(tmp)
                    }
                } else {
                    failed = chosen.map { $0.label ?? "NNK" }
                }
                App.log.info("FACES grabs saved \(saved), failed \(failed.count)")
                DispatchQueue.main.async {
                    if !failed.isEmpty {
                        FaceWindow.alert("\(saved) face grab\(saved == 1 ? "" : "s") saved, \(failed.count) not",
                                         "Not saved: \(failed.joined(separator: ", ")). The picture could not be read again, or the folder could not be written. Nothing was replaced.")
                    }
                }
            }
        }
    }

    static func png(_ im: CGImage) -> Data? {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, im, nil)
        return CGImageDestinationFinalize(dest) ? d as Data : nil
    }
}

// MARK: - Views

/// Cmd-S = Save Grabs, Esc closes (the face tool's keys).
final class FaceNSWindow: NSWindow {
    var onSave: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers?.lowercased() == "s" {
            onSave?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// Pictures dropped on the window are analysed (several: with the filmstrip).
final class FaceDropView: NSView {
    var onDrop: (([String]) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private func paths(_ s: NSDraggingInfo) -> [String] {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.map { $0.path }.filter { PhotoFormats.isImage(Paths.lastComponent($0)) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return paths(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = FacePictures.choose(paths(sender), isRaw: { PhotoFormats.isRaw(Paths.lastComponent($0)) })
        guard !p.isEmpty else { return false }
        onDrop?(p)
        return true
    }
}

/// The picture with the faces marked: grey boxes, "Name - distance" under each, selected faces in colour.
final class MarkedImageView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var faces: [IdentifiedFace] = [] { didSet { needsDisplay = true } }
    var selected = Set<Int>() { didSet { needsDisplay = true } }
    var background = NSColor(calibratedWhite: 225.0 / 255.0, alpha: 1)
    var onClick: (() -> Void)?
    override var isFlipped: Bool { return true }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
        guard let im = image, im.width > 0, im.height > 0 else { return }
        let s = min(bounds.width / CGFloat(im.width), bounds.height / CGFloat(im.height))
        let w = CGFloat(im.width) * s, h = CGFloat(im.height) * s
        let r = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        NSImage(cgImage: im, size: NSSize(width: im.width, height: im.height))
            .draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        // Boxes are in the analysed picture's pixels; a thumbnail shown while loading has no faces.
        for (i, f) in faces.enumerated() where f.face.box.count == 4 {
            let b = f.face.box.map { CGFloat($0) * s }
            let box = NSRect(x: r.minX + b[0], y: r.minY + b[1], width: b[2] - b[0], height: b[3] - b[1])
            let sel = selected.contains(i)
            (sel ? NSColor.systemYellow : NSColor(calibratedWhite: 67.0 / 255.0, alpha: 1)).setStroke()
            let path = NSBezierPath(rect: box)
            path.lineWidth = max(1, box.width / 30) + (sel ? 1 : 0)
            path.stroke()
            let name = f.label ?? "Unknown"
            let text = f.match.person == nil ? name : name + String(format: " - %.2f", f.match.distance)
            let sh = NSShadow()
            sh.shadowColor = NSColor.black
            sh.shadowBlurRadius = 2
            sh.shadowOffset = .zero
            let font = NSFont.boldSystemFont(ofSize: max(9, min(16, box.width / 7)))
            let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white, .shadow: sh])
            a.draw(at: NSPoint(x: box.minX, y: box.maxY + 2))
        }
    }

    override func mouseUp(with event: NSEvent) { if image != nil { onClick?() } }
}

/// The face tool's distance bar ("thermometer"): 0.35 (very sure) to 0.70; full when there is no name.
final class DistanceBar: NSView {
    var distance: Float? { didSet { needsDisplay = true; toolTip = distance.map { String(format: "distance %.2f (a match is under %.2f)", $0, FaceDB.matchDistance) } } }
    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        NSColor.controlBackgroundColor.setFill()
        track.fill()
        NSColor.gridColor.setStroke()
        track.stroke()
        let d = distance ?? 0.70
        let frac = CGFloat(min(1, max(0.02, (d - 0.35) / 0.35)))
        let w = bounds.width * frac
        // Inverted, as the face tool's: the bar grows from the right.
        let fill = NSRect(x: bounds.width - w, y: 0, width: w, height: bounds.height).insetBy(dx: 1, dy: 1)
        let c: NSColor = distance == nil ? NSColor.tertiaryLabelColor : (d < 0.5 ? NSColor.systemGreen : d < FaceDB.matchDistance ? NSColor.systemOrange : NSColor.systemRed)
        c.setFill()
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
}

/// Delete / Backspace takes faces off the list; Cmd-C copies their names.
final class FacesTable: NSTableView {
    var onDelete: (() -> Void)?
    var onCopy: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?(); return }
        super.keyDown(with: event)
    }
    @objc func copy(_ sender: Any?) { onCopy?() }
}

/// One cell per picture: a spinner while it waits, then its thumbnail and how many faces.
final class FilmstripView: NSView {
    static let cellWidth: CGFloat = 92
    static let cellHeight: CGFloat = 78
    var jobs: [FaceJob] = [] { didSet { updateSize() } }
    var selectedID: Int?
    var onSelect: ((Int) -> Void)?
    var thumbNeeded: ((FaceJob) -> Void)?
    private var phase: CGFloat = 0
    override var isFlipped: Bool { return true }
    override var acceptsFirstResponder: Bool { return true }

    private func updateSize() {
        let w = max(CGFloat(jobs.count) * FilmstripView.cellWidth, superview?.bounds.width ?? 0)
        if frame.size != NSSize(width: w, height: FilmstripView.cellHeight) { setFrameSize(NSSize(width: w, height: FilmstripView.cellHeight)) }
    }

    func spin() {
        phase += 0.35
        // Only the cells on screen that are waiting.
        let vis = visibleRect
        let first = max(0, Int(vis.minX / FilmstripView.cellWidth)), last = min(jobs.count - 1, Int(vis.maxX / FilmstripView.cellWidth))
        guard first <= last else { return }
        for i in first...last where jobs[i].state == .queued || jobs[i].state == .working { setNeedsDisplay(cellRect(i)) }
    }

    private func cellRect(_ i: Int) -> NSRect {
        return NSRect(x: CGFloat(i) * FilmstripView.cellWidth, y: 0, width: FilmstripView.cellWidth, height: FilmstripView.cellHeight)
    }

    func scrollToJob(_ id: Int) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        scrollToVisible(cellRect(i))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.fill()
        guard !jobs.isEmpty else { return }
        let first = max(0, Int(dirtyRect.minX / FilmstripView.cellWidth)), last = min(jobs.count - 1, Int(dirtyRect.maxX / FilmstripView.cellWidth))
        guard first <= last else { return }
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor]
        for i in first...last {
            let j = jobs[i]
            let cell = cellRect(i).insetBy(dx: 4, dy: 3)
            let pic = NSRect(x: cell.minX, y: cell.minY, width: cell.width, height: cell.height - 15)
            if j.id == selectedID {
                NSColor.selectedControlColor.setFill()
                NSBezierPath(roundedRect: cellRect(i).insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
            }
            if j.thumb == nil { thumbNeeded?(j) }
            if let t = j.thumb, t.width > 0, t.height > 0 {
                let s = min(pic.width / CGFloat(t.width), pic.height / CGFloat(t.height))
                let w = CGFloat(t.width) * s, h = CGFloat(t.height) * s
                let r = NSRect(x: pic.midX - w / 2, y: pic.midY - h / 2, width: w, height: h)
                NSImage(cgImage: t, size: NSSize(width: t.width, height: t.height))
                    .draw(in: r, from: .zero, operation: .sourceOver, fraction: j.state == .done ? 1 : 0.45, respectFlipped: true, hints: nil)
            } else {
                NSColor.gridColor.setFill()
                pic.insetBy(dx: 10, dy: 4).fill()
            }
            var label = ""
            switch j.state {
            case .queued, .working:
                drawSpinner(NSPoint(x: pic.midX, y: pic.midY), bright: j.state == .working)
                label = j.state == .working ? "analysing" : ""
            case .done: label = j.faces.isEmpty ? "no faces" : "\(j.faces.count) face\(j.faces.count == 1 ? "" : "s"), \(j.faces.filter { $0.label != nil }.count) known"
            case .failed: label = "not read"
            case .stopped: label = "stopped"
            }
            let a = NSAttributedString(string: label, attributes: small)
            let sz = a.size()
            a.draw(in: NSRect(x: cell.midX - min(sz.width, cell.width) / 2, y: cell.maxY - 13, width: min(sz.width, cell.width), height: 13))
        }
    }

    private func drawSpinner(_ c: NSPoint, bright: Bool) {
        let r: CGFloat = 9
        for k in 0..<12 {
            let a = CGFloat(k) / 12 * 2 * .pi + phase
            let p = NSBezierPath()
            p.move(to: NSPoint(x: c.x + cos(a) * r * 0.5, y: c.y + sin(a) * r * 0.5))
            p.line(to: NSPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r))
            p.lineWidth = 2
            p.lineCapStyle = .round
            NSColor(calibratedWhite: bright ? 0.15 : 0.45, alpha: 0.15 + 0.85 * CGFloat(k) / 12).setStroke()
            p.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let i = Int(p.x / FilmstripView.cellWidth)
        if i >= 0 && i < jobs.count { onSelect?(jobs[i].id) }
    }

    override func keyDown(with event: NSEvent) {
        guard let cur = jobs.firstIndex(where: { $0.id == selectedID }) else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123: if cur > 0 { onSelect?(jobs[cur - 1].id) }               // left
        case 124: if cur + 1 < jobs.count { onSelect?(jobs[cur + 1].id) }  // right
        default: super.keyDown(with: event)
        }
    }
}

/// A click on the picture: shown large; a click (or Esc) closes it (the face tool's PVDialog).
final class LargeFacePicture: NSWindowController {
    private static var current: LargeFacePicture?
    static func show(_ im: CGImage, faces: [IdentifiedFace], title: String) {
        let vis = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let s = min(vis.width * 0.85 / CGFloat(im.width), vis.height * 0.85 / CGFloat(im.height), 1.5)
        let size = NSSize(width: CGFloat(im.width) * s, height: CGFloat(im.height) * s)
        let w = FaceNSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        let v = MarkedImageView()
        v.image = im
        v.faces = faces
        v.background = NSColor.black
        v.onClick = { w.performClose(nil) }
        w.contentView = v
        w.center()
        let c = LargeFacePicture(window: w)
        current = c
        c.showWindow(nil)
    }
}
