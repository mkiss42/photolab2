// ThumbnailGrid.swift
// Thumbnail view, drawn by hand: only the cells on screen are drawn and only their thumbnails are
// loaded (RAW: the embedded camera preview), so it stays fast with thousands of pictures.
// Selection is mirrored into the list, so every command (rename, trash, info, preview...) works the same.
// Drag from a thumbnail to move/copy files (FileDrag rules); drag from empty space to select a range.

import AppKit
import Quartz

final class ThumbnailGrid: NSView {
    // MARK: Data
    private(set) var entries: [FileEntry] = []
    private var indexByPath: [String: Int] = [:]
    /// Image names that have an XMP sidecar next to them (badge).
    /// Pictures (paths) that have an XMP sidecar in their own folder.
    var sidecarPaths: Set<String> = []
    /// 0.16 Include subfolders: pictures come from many folders; each caption names its folder
    /// (relative to this one).
    var folderRoot: String? = nil
    /// Rating / label for badges (photography mode).
    var facts: [String: PhotoFacts] = [:]
    var thumbSize: CGFloat = 160 {
        didSet { relayout(); needsDisplay = true }
    }

    private(set) var selection = IndexSet()
    private var anchor: Int?
    /// 0.18.10: the moving end of a Shift-selection (arrows move from here, not from the selection's edge).
    private var cursor: Int?

    // MARK: Callbacks
    var onSelectionChanged: (([String]) -> Void)?
    var onOpen: ((FileEntry) -> Void)?
    var onSpace: (() -> Void)?
    var onOptionSpace: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onTab: (() -> Bool)?
    var onFocus: (() -> Void)?
    /// Option-click on an item (folders open in a new pane). Returns true if handled.
    var onOptionClick: ((FileEntry) -> Bool)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }
    var onRename: (() -> Void)?
    var onGoUp: (() -> Void)?
    /// Files dropped: (paths, destination folder, move).
    var onDrop: (([String], String, Bool) -> Void)?
    /// Photography mode: keys 0-5 rate the selection.
    var onRate: ((Int) -> Void)?
    var onColorClass: ((Int) -> Void)?
    /// The folder a drop on empty space goes into (nil = no drops, e.g. search results).
    var dropFolder: (() -> String?)?
    /// alpha.84: a path dragged in from Comm - the pane goes there (path, is a folder).
    var onGoTo: ((String, Bool) -> Void)?

    // Mouse tracking: drag files from a thumbnail, or drag a selection rectangle from empty space.
    private var downPoint: NSPoint?
    private var downEvent: NSEvent?
    private var downIndex: Int?
    /// Plain click on an item that was already selected: the group stays selected so it can be dragged;
    /// if the mouse comes up without a drag, only that item stays selected (as in Finder).
    private var collapseOnUp: Int?
    private var dragStarted = false
    private var bandStart: NSPoint?
    /// alpha.93: a Cmd-click on a thumbnail that may become a Cmd-drag selection box (the selection before).
    /// alpha.96 (user): Cmd + drag from a thumbnail "paints" a selection - every thumbnail the pointer passes
    /// over is added, along any path; no box is drawn. (alpha.93 drew a box.)
    private var cmdPaintFrom: Int?
    private var cmdPainting = false
    private var cmdPaintLast: NSPoint?
    private var bandRect: NSRect?
    private var bandBase = IndexSet()
    /// Photography mode (not plain thumbnails): dragged pictures take their XMP sidecars along.
    var photoMode = false {
        didSet { if photoMode != oldValue { relayout(); needsDisplay = true } }
    }
    // Drop highlight
    private var dropIndex: Int?
    private var dropOnAll = false
    /// alpha.88 (user, contact sheet and combo windows): files dragged in from elsewhere with no modifier key
    /// get two drop areas over the sheet - "Copy / Move here" (as before) and "Open in Contact Sheet"
    /// (`onOpenDrop`: a new tab). With Option, Command or Control held it is the file operation at once, as
    /// before; a drag from this sheet itself (onto a folder in it) too. Folders dragged from the combo
    /// window's tree just open. `openOnly`: the sheet shows nothing to copy into (the empty combo sheet).
    /// alpha.106 (user): the question is gone - a drop on the grid copies / moves, a drop on the pane's bar
    /// opens tabs; the pane offers Open only for the empty combo sheet (nothing to copy into).
    var onOpenDrop: (([String]) -> Void)?
    /// alpha.90: pictures dragged onto the Dock's Trash (the pane moves them to the Trash, as Finder does).
    var onDraggedToTrash: (([String]) -> Void)?
    var offersOpen: (() -> Bool)?
    var openOnly: (() -> Bool)?
    private var chooser = false
    private var chooserZone: Int?             // 0 Copy / Move, 1 Open
    private var chooserCopyOp: NSDragOperation = []
    var contextMenu: (() -> NSMenu?)?

    // MARK: Thumbnails
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = max(400, Prefs.thumbMemoryMB * 4)
        return c
    }()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = Prefs.thumbThreads
        q.qualityOfService = .userInitiated
        return q
    }()
    private var pending = Set<String>() {
        didSet { if pending.isEmpty != oldValue.isEmpty { onBusyChanged?(!pending.isEmpty) } }
    }
    /// PhotoLab: thumbnails being made (true) / all done (false) - the pane's spinner.
    var onBusyChanged: ((Bool) -> Void)?
    /// Latest cached thumbnail per file (any size), for windows that want something to show at once.
    private static var latestKey: [String: String] = [:]

    /// Clear All Disposable Caches (main thread).
    static func clearMemory() {
        cache.removeAllObjects()
        cellCache.removeAllObjects()
        latestKey.removeAll()
    }

    static var memoryCount: Int { return latestKey.count }

    /// alpha.67 (user: after a rename the thumbnails did not update at once): a renamed file keeps its
    /// thumbnail - the picture did not change, only the path its cache key is made from.
    static func carryThumbnails(_ pairs: [(from: String, to: String)]) {
        for p in pairs {
            guard let k = latestKey[p.from], k.hasPrefix(p.from + "|"), let img = cache.object(forKey: NSString(string: k)) else { continue }
            let nk = p.to + String(k.dropFirst(p.from.count))
            cache.setObject(img, forKey: NSString(string: nk))
            latestKey[p.to] = nk
            if let n = turns[p.from] { turns[p.to] = n }
        }
    }

    /// alpha.67: the renamed items change in place at once (new name, same picture): only their tiles are
    /// drawn again; the folder's reload that follows finds their thumbnails ready.
    func renamed(_ pairs: [(from: String, to: String)]) {
        ThumbnailGrid.carryThumbnails(pairs)
        PhotoFactsStore.shared.renamed(pairs)
        for p in pairs {
            if let f = facts[p.from] { facts[p.to] = f }      // the stars, labels and camera line stay under the tile
            guard let i = indexByPath[p.from], i < entries.count else { continue }
            entries[i] = entries[i].renamed(to: p.to)
            indexByPath[p.from] = nil
            indexByPath[p.to] = i
            setNeedsDisplay(rect(of: i))
        }
    }

    static func cachedThumbnail(for path: String) -> NSImage? {
        guard let k = latestKey[path] else { return nil }
        return cache.object(forKey: NSString(string: k))
    }
    private let wantedLock = NSLock()
    private var wanted = Set<String>()
    /// alpha.77: which listing a slow-lane request belongs to (changes with every listing; under wantedLock).
    private var listGen = 0

    private let pad: CGFloat = 10
    /// Names wrap onto up to 3 lines (then are truncated), plus one line of badges.
    private var lineHeight: CGFloat { return ceil(ThemeManager.shared.smallFont.pointSize * 1.3) }
    private var captionHeight: CGFloat {
        // PhotoLab (P17, PhotoLab 1's tiles): in Photography mode the name (2 lines), the chosen
        // metadata rows, a badge line and the star row on its colour-class band.
        if photoMode { return lineHeight * CGFloat(3 + ThumbnailGrid.sheetRows.count) + starRowHeight + 12 }
        return lineHeight * 4 + 6
    }
    private var starRowHeight: CGFloat { return lineHeight + 6 }

    // MARK: PhotoLab sheet rows (Settings > Photography > Contact sheet rows)

    static let rowChoices: [(id: String, title: String)] = [
        ("camera", "Camera"), ("lens", "Lens"), ("dimensions", "Dimensions"), ("size", "File size"),
        ("date", "Date taken"), ("exposure", "Exposure (shutter, aperture, ISO)"), ("modified", "Date modified"),
    ]
    static var sheetRows: [String] {
        get { return UserDefaults.standard.stringArray(forKey: "sheetRows") ?? ["camera", "date"] }
        set { UserDefaults.standard.set(Array(newValue.prefix(4)), forKey: "sheetRows") }
    }

    private func rowText(_ id: String, _ e: FileEntry, _ f: PhotoFacts?) -> String {
        switch id {
        case "camera": return f?.camera ?? ""
        case "lens": return f?.lens ?? ""
        case "dimensions": return (f?.width ?? 0) > 0 ? "\(f!.width) \u{00D7} \(f!.height)" : ""
        case "size": return Listing.sizeText(e.size)
        case "date": return f?.dateTaken.map(DisplayDate.exif) ?? ""
        case "modified": return DisplayDate.minute(e.modified)
        case "exposure":
            var p: [String] = []
            if let t = f?.exposure, t > 0 { p.append(t >= 1 ? String(format: "%.1f s", t) : "1/\(Int((1 / t).rounded())) s") }
            if let a = f?.fNumber, a > 0 { p.append(String(format: "f/%.1f", a)) }
            if let i = f?.iso { p.append("ISO \(i)") }
            return p.joined(separator: "  ")
        default: return ""
        }
    }

    /// The star row of a cell (Photography mode): five stars on the colour-class band.
    private func starRect(cell r: NSRect) -> NSRect {
        return NSRect(x: r.minX + 6, y: r.maxY - starRowHeight - 4, width: r.width - 12, height: starRowHeight)
    }

    /// Which star (1-5) is at `p` in cell `i`, or nil.
    private func star(at p: NSPoint, cell i: Int) -> Int? {
        guard photoMode, i < entries.count, PhotoFormats.isImage(entries[i].name) else { return nil }
        let sr = starRect(cell: rect(of: i))
        guard sr.contains(p) else { return nil }
        let w: CGFloat = 16
        let left = sr.midX - w * 2.5
        let k = Int((p.x - left) / w) + 1
        return k >= 1 && k <= 5 ? k : nil
    }

    /// Click on a star: that rating (the same star again: no rating). Returns true when it was a star.
    var onRateOne: ((Int, Int) -> Void)?
    private var cellWidth: CGFloat { return thumbSize + 16 }
    private var cellHeight: CGFloat { return thumbSize + 12 + captionHeight }
    private var columns: Int { return max(1, Int((bounds.width - pad) / (cellWidth + pad))) }

    /// Apple's Quick Look (Cmd-Y) asks the focused view for its items.
    weak var quickLook: QuickLookSource?

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        return quickLook != nil
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        quickLook?.begin(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        quickLook?.end(panel)
    }

    override var isFlipped: Bool { return true }
    override var acceptsFirstResponder: Bool { return true }

    // MARK: Content

    /// The pane is closing (0.17.1): stop the thumbnail reads and every callback into the pane.
    // PhotoLab: live Finder tags in the contact sheet (FSEvents + the 5 s light check on shares).
    private var tagObs: NSObjectProtocol?
    private var tagTimer: Timer?

    private var pendingObs: NSObjectProtocol?

    private func watchTags() {
        if pendingObs == nil {
            pendingObs = NotificationCenter.default.addObserver(forName: MetaPending.changed, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleTiles()
            }
        }
        if tagObs != nil { return }
        tagObs = NotificationCenter.default.addObserver(forName: .findTagsRead, object: nil, queue: .main) { [weak self] n in
            guard let s = self, let paths = n.userInfo?["paths"] as? [String] else { return }
            for p in paths { if let i = s.indexByPath[p], i < s.entries.count { s.setNeedsDisplay(s.rect(of: i)) } }
        }
        tagTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let s = self, let w = s.window, w.isVisible, w.occlusionState.contains(.visible),
                let first = s.entries.first, IOLog.isNetworkPath(first.path) else { return }
            let vis = s.visibleRect
            let c = s.columns
            let firstRow = max(0, Int((vis.minY - s.pad) / (s.cellHeight + s.pad)))
            let lastRow = Int((vis.maxY - s.pad) / (s.cellHeight + s.pad))
            let from = min(s.entries.count, firstRow * c), to = min(s.entries.count, (lastRow + 1) * c)
            if from < to { TagCache.shared.recheck(s.entries[from..<to].map { $0.path }) }
        }
    }

    func shutdown() {
        if let o = tagObs { NotificationCenter.default.removeObserver(o); tagObs = nil }
        if let o = pendingObs { NotificationCenter.default.removeObserver(o); pendingObs = nil }
        tagTimer?.invalidate(); tagTimer = nil
        if let o = scrollObserver { NotificationCenter.default.removeObserver(o); scrollObserver = nil }
        if let o = occlusionObs { NotificationCenter.default.removeObserver(o); occlusionObs = nil }
        wantedLock.lock(); listGen += 1; wantedLock.unlock()
        onScreen.value = false
        track.cancelAllOperations()
        queue.cancelAllOperations()
        onSelectionChanged = nil; onOpen = nil; onSpace = nil; onOptionSpace = nil; onEscape = nil
        onTab = nil; onFocus = nil; onOptionClick = nil; onRename = nil
        entries = []
        indexByPath = [:]
        selection = IndexSet()
    }

    func setEntries(_ list0: [FileEntry], selected: [String]) {
        defer { placeNameOverlay() }   // alpha.146: kept while its picture is still here
        watchTags()
        // 0.18.14: a share's listing taken while files are renamed can name a file twice: shown once.
        var seen = Set<String>()
        let list = list0.filter { seen.insert($0.path).inserted }
        entries = list
        indexByPath = [:]
        for (i, e) in list.enumerated() { indexByPath[e.path] = i }
        selection = IndexSet(selected.compactMap { indexByPath[$0] })
        anchor = selection.first; cursor = anchor
        wantedLock.lock(); wanted.removeAll(); listGen += 1; wantedLock.unlock()
        queue.cancelAllOperations()
        track.cancelAllOperations()
        trackStarted = false
        labAsked = false
        pending.removeAll()
        relayout()
        needsDisplay = true
    }

    /// Selection set from outside (the list); no callback.
    func setSelection(paths: [String]) {
        let s = IndexSet(paths.compactMap { indexByPath[$0] })
        if s == selection { return }
        selection = s
        anchor = s.first; cursor = anchor
        needsDisplay = true
        if let f = s.first { scrollTo(f) }
    }

    var selectedPaths: [String] { return selection.compactMap { $0 < entries.count ? entries[$0].path : nil } }

    func relayout() {
        defer { placeNameOverlay() }   // alpha.146: the whole name follows its picture
        guard let clip = superview else { return }
        let rows = (entries.count + columns - 1) / columns
        let h = max(clip.bounds.height, CGFloat(rows) * (cellHeight + pad) + pad)
        if frame.size != NSSize(width: clip.bounds.width, height: h) {
            setFrameSize(NSSize(width: clip.bounds.width, height: h))
        }
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        relayout()
    }

    private func rect(of i: Int) -> NSRect {
        let c = columns
        let row = i / c, col = i % c
        let used = CGFloat(c) * cellWidth + CGFloat(c - 1) * pad
        let left = max(pad, (bounds.width - used) / 2)
        return NSRect(x: left + CGFloat(col) * (cellWidth + pad), y: pad + CGFloat(row) * (cellHeight + pad),
                      width: cellWidth, height: cellHeight)
    }

    private func index(at p: NSPoint) -> Int? {
        let c = columns
        let used = CGFloat(c) * cellWidth + CGFloat(c - 1) * pad
        let left = max(pad, (bounds.width - used) / 2)
        let col = Int((p.x - left) / (cellWidth + pad))
        let row = Int((p.y - pad) / (cellHeight + pad))
        if p.x < left || col < 0 || col >= c || row < 0 { return nil }
        let i = row * c + col
        guard i < entries.count, rect(of: i).contains(p) else { return nil }
        return i
    }

    func scrollTo(_ i: Int) {
        guard i >= 0 && i < entries.count else { return }
        scrollToVisible(rect(of: i).insetBy(dx: 0, dy: -pad))
    }

    // MARK: Drawing

    private var pixelBucket: Int {
        let scale = window?.backingScaleFactor ?? 1
        let px = thumbSize * scale
        return Int(min(1024, max(256, (px / 256).rounded(.up) * 256)))
    }

    private func key(_ e: FileEntry) -> String {
        let t = ThumbnailGrid.turns[e.path].map { "|t\($0)" } ?? ""
        return "\(e.path)|\(e.size)|\(e.modified)|\(pixelBucket)\(t)"
    }

    /// alpha.73: pictures turned (Rotate Left / Right) since launch - part of their thumbnails' memory key, so
    /// the turned picture is made again even when its file's size and date did not change (main thread).
    private static var turns: [String: Int] = [:]
    static func turned(_ path: String) {
        turns[path, default: 0] += 1
        cellCache.removeAllObjects()                 // alpha.109: no ready-drawn cell of the old shape survives
        if let k = latestKey[path] { cache.removeObject(forKey: NSString(string: k)) }
        latestKey[path] = nil
        NotificationCenter.default.post(name: ThumbnailGrid.turnedNote, object: path)
    }
    static let turnedNote = Notification.Name("PhotoLabPictureTurned")

    /// 0.17.4: Glass behind the thumbnails - the background is left see-through.
    var glassBehind = false

    // MARK: 0.18.10 ready-drawn cells
    // Each cell (picture, name, badges, selection) is drawn once into a bitmap at the screen's pixel size
    // and kept in memory; drawing the view while scrolling only copies those bitmaps. A cell is drawn
    // again only when something on it changes (its picture arrives, selection, stars, labels, size, theme).

    private static let cellCache: NSCache<NSString, CGImageBox> = {
        let c = NSCache<NSString, CGImageBox>()
        c.totalCostLimit = Prefs.thumbMemoryMB * 1_048_576
        return c
    }()

    static func applyMemorySetting() {
        cellCache.totalCostLimit = Prefs.thumbMemoryMB * 1_048_576
        cache.countLimit = max(400, Prefs.thumbMemoryMB * 4)
    }

    private var themeSig = ""

    private func cellKey(_ i: Int, _ e: FileEntry, thumbKey k: String, hasImage: Bool) -> String {
        var key = k + "|" + (hasImage ? "i" : "n") + (selection.contains(i) ? "S" : "-") + "|\(thumbSize)|" + themeSig
        if let f = facts[e.path] { key += "|\(f.rating ?? 99),\(f.label ?? ""),\(f.colorClass ?? 0)" }
        if sidecarPaths.contains(e.path) { key += "|x" }
        if let t = twinBadges[e.path] { key += "|" + t }
        if let t = GoodbyeExampleStore.badge(e.path) { key += "|" + t }
        let colors = TagCache.shared.colors(e.path)
        if !colors.isEmpty { key += "|t" + colors.map(String.init).joined(separator: ",") }
        if folderRoot != nil { key += "|r" }
        if photoMode { key += "|p" + ThumbnailGrid.sheetRows.joined(separator: ",") }
        if Finish.depth > 0 || Finish.glow > 0 { key += "|f\(Finish.depth),\(Finish.glow)" }
        return key
    }

    override var isOpaque: Bool { return !glassBehind }

    // MARK: PhotoLab tiles (ported from PhotoLab 2's contact sheet)
    // Each cell on screen (and half a screen around it) is a CALayer: its caption, badges and selection
    // in one small ready-drawn bitmap, its picture as a second layer holding the thumbnail itself.
    // Scrolling moves layers on the GPU - nothing is drawn; a thumbnail arriving only sets a layer's
    // picture; a caption is drawn again only when something on it changes. The view draws nothing.

    private final class Tile: CALayer {
        let picture = CALayer()
        /// PhotoLab: turns while the picture's metadata change is still being written.
        let spinner = CAShapeLayer()
        var spinning = false
        var captionKey: NSString?
        var pictureKey: String?
        override init() {
            super.init()
            let none: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
                                            "hidden": NSNull(), "opacity": NSNull(), "frame": NSNull(), "shadowOpacity": NSNull()]
            actions = none
            picture.actions = none
            picture.contentsGravity = .resizeAspect   // alpha.109: never squeezed, whatever the frame
            addSublayer(picture)
            spinner.actions = none
            spinner.fillColor = nil
            spinner.lineWidth = 2.5
            spinner.lineCap = .round
            spinner.strokeColor = NSColor.white.cgColor
            spinner.shadowColor = NSColor.black.cgColor
            spinner.shadowOpacity = 0.6
            spinner.shadowRadius = 2
            spinner.shadowOffset = .zero
            spinner.isHidden = true
            addSublayer(spinner)
        }

        func setSpinning(_ on: Bool, in box: CGRect) {
            if on == spinning { return }
            spinning = on
            spinner.isHidden = !on
            if on {
                let s: CGFloat = 22
                spinner.frame = CGRect(x: box.maxX - s - 6, y: box.minY + 6, width: s, height: s)
                spinner.path = CGPath(ellipseIn: CGRect(x: 2, y: 2, width: s - 4, height: s - 4), transform: nil)
                spinner.strokeEnd = 0.75
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = 0
                a.toValue = -2 * Double.pi
                a.duration = 0.9
                a.repeatCount = .infinity
                spinner.add(a, forKey: "spin")
            } else {
                spinner.removeAnimation(forKey: "spin")
            }
        }
        override init(layer: Any) { super.init(layer: layer) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    /// Band selection and drop highlight, above the tiles.
    private final class Overlay: NSView {
        weak var grid: ThumbnailGrid?
        override var isFlipped: Bool { return true }
        override func hitTest(_ point: NSPoint) -> NSView? { return nil }
        override func draw(_ dirtyRect: NSRect) { grid?.drawOverlays() }
    }

    // MARK: PhotoLab background track (from PhotoLab 2; alpha.77 P3: lab first, one lane for the app)
    // After the pictures on screen, the rest of the folder's thumbnails are made and kept on disk
    // (Caches/PhotoLab/Thumbs), so scrolling there later - or coming back tomorrow - needs no read from the
    // share. alpha.77: from the screen onwards, then the pictures before it; in batches of 150, each first
    // asked of the other PhotoLabs (their caches, or the host from its own disk) and made here only when
    // nobody sends it; one picture at a time for the whole app (every pane shares the lane). It waits while
    // this pane's pictures on screen (or any Quick Look thumbnail) are being made, while the pane is not
    // on screen and while a copy or move of ours works in the folder; it stops when the folder changes.
    // Thumbnails that cannot be made are remembered for the session. Memory is not used for them.
    private let track: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()
    private var trackStarted = false
    /// One background thumbnail at a time, over every pane of every window.
    private static let trackGate = DispatchSemaphore(value: 1)
    /// alpha.77: Quick Look thumbnails, one at a time for the whole app (ThumbTrack's slow lane).
    private static let slowLane: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()
    /// alpha.77: thumbnails that could not be made (key = path, size, date, size bucket).
    static let failures = ThumbFailures()
    /// The pane is on screen (window visible and not covered, grid not hidden); read by the track.
    private let onScreen = SharedFlag(false)
    private var occlusionObs: NSObjectProtocol?

    private func updateOnScreen() {
        guard let w = window else { onScreen.value = false; return }
        onScreen.value = w.isVisible && w.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let o = occlusionObs { NotificationCenter.default.removeObserver(o); occlusionObs = nil }
        if let w = window {
            occlusionObs = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
                self?.updateOnScreen()
            }
        }
        updateOnScreen()
    }

    override func viewDidHide() { super.viewDidHide(); updateOnScreen() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateOnScreen() }

    private func startBackgroundTrack() {
        trackStarted = true
        guard App.thumbs != nil, entries.count <= 20_000 else { return }
        updateOnScreen()
        let px = pixelBucket
        let all = entries
        let rowH = cellHeight + pad
        let firstOnScreen = rowH > 0 ? max(0, Int((visibleRect.minY - pad) / rowH)) * columns : 0
        let work: [(entry: FileEntry, key: String)] = ThumbTrack.order(count: all.count, start: firstOnScreen).compactMap { (i: Int) -> (entry: FileEntry, key: String)? in
            let e = all[i]
            return e.kind == .file && ThumbTrack.hasThumbnail(e.name) ? (entry: e, key: self.key(e)) : nil
        }
        if work.isEmpty { return }
        let fg = queue
        let shown = onScreen
        let lab = LabThumbs.shared.askContext()
        let op = BlockOperation()
        op.addExecutionBlock { [weak op] in
            func stopped() -> Bool { return op?.isCancelled ?? true }
            // This pane may read now: its pictures on screen are done, it is on screen, no copy/move of ours there.
            func mayGo(_ folder: String) -> Bool {
                while fg.operationCount > 0 || ThumbnailGrid.slowLane.operationCount > 0 || !shown.value
                        || BusyFolders.isBusy(folder) {
                    if stopped() { return false }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                return !stopped()
            }
            guard let store = App.thumbs else { return }
            func have(_ w: (entry: FileEntry, key: String)) -> Bool {
                return store.has(path: w.entry.path + "|\(px)", size: w.entry.size, modified: w.entry.modified)
                    || ThumbnailGrid.failures.contains(w.key)
            }
            var made = 0, fromLab = 0, failed = 0
            var askLab = lab != nil
            for part in ThumbTrack.batches(work, size: ThumbTrack.batch) {
                if stopped() { return }
                var missing = part.filter { !have($0) }
                if missing.isEmpty { continue }
                if askLab, let lab = lab {
                    guard mayGo(Paths.parent(missing[0].entry.path)) else { return }
                    let got = LabThumbs.shared.fetchNow(missing.map { $0.entry }, px: px, peers: lab.peers, me: lab.me, cancelled: stopped)
                    fromLab += got
                    if got == 0 { askLab = false }        // nobody has this folder's: stop asking
                    else { missing = missing.filter { !have($0) } }
                }
                for w in missing {
                    guard mayGo(Paths.parent(w.entry.path)) else { return }
                    ThumbnailGrid.trackGate.wait()
                    let ok = ImageMeta.thumbnail(path: w.entry.path, maxPixels: px, size: w.entry.size, modified: w.entry.modified) != nil
                    ThumbnailGrid.trackGate.signal()
                    if ok { made += 1 }
                    else if ThumbTrack.quickLookAfterOwn(name: w.entry.name, size: w.entry.size) {
                        ThumbnailGrid.failures.add(w.key)        // Quick Look was tried too
                        failed += 1
                    }
                }
            }
            if made + fromLab + failed > 0 {
                App.log.info("Background thumbnails: \(made) made here, \(fromLab) from other Macs, \(failed) without a picture (\(work.count) in the folder)")
            }
        }
        track.addOperation(op)
    }

    private var tiles: [Int: Tile] = [:]
    private var lastOnScreen: [String] = []
    private var spare: [Tile] = []
    private var overlay: Overlay?
    private var tilesScheduled = false
    private var scrollObserver: NSObjectProtocol?

    override var wantsUpdateLayer: Bool { return true }

    override func updateLayer() {
        layer?.backgroundColor = glassBehind ? NSColor.clear.cgColor : ThemeManager.shared.background.cgColor
        overlay?.needsDisplay = true
        updateTiles()
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        scheduleTiles()
    }

    override var needsDisplay: Bool {
        didSet { if needsDisplay { scheduleTiles(); overlay?.needsDisplay = true } }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        overlay?.frame = bounds
        scheduleTiles()
    }

    private func setUpLayers() {
        guard overlay == nil else { return }
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        let o = Overlay(frame: bounds)
        o.grid = self
        o.autoresizingMask = [.width, .height]
        addSubview(o)
        overlay = o
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let o = scrollObserver { NotificationCenter.default.removeObserver(o); scrollObserver = nil }
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        // Scrolling: tiles for what comes into view are made at once (no blank cells, no draw calls).
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            self?.updateTiles()
            self?.hideNameOverlay()          // alpha.146: the whole name goes when the sheet scrolls
        }
    }

    // MARK: The whole name (alpha.146, user)
    // A click on a picture's name shows the whole name, selectable, laid over the sheet where the name is - as wide
    // as the name's place, as tall as it needs (over whatever is below). It goes on the next click, scroll or
    // relayout. (The Elvis Browser does the same with a text box it lays over the name.)

    private var nameOverlay: NSTextField?
    private var nameOverlayPath: String?
    private var nameOverlayOnUp: Int?

    func hideNameOverlay() {
        nameOverlay?.removeFromSuperview()
        nameOverlay = nil
        nameOverlayPath = nil
    }

    private func placeNameOverlay() {
        guard let p = nameOverlayPath else { return }
        if let i = indexByPath[p], i < entries.count { showNameOverlay(i) } else { hideNameOverlay() }
    }

    private func showNameOverlay(_ i: Int) {
        hideNameOverlay()
        guard i < entries.count else { return }
        nameOverlayPath = entries[i].path
        let tm = ThemeManager.shared
        let r = rect(of: i)
        let box = NSRect(x: r.minX + 8, y: r.minY + 6, width: thumbSize, height: thumbSize)
        let n = nameRect(cell: r, box: box)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping          // at spaces and dashes; a long run without them anywhere
        let text = NSAttributedString(string: entries[i].name, attributes: [.font: tm.smallFont, .foregroundColor: tm.text, .paragraphStyle: style])
        let w = n.width + 4
        let h = ceil(text.boundingRect(with: NSSize(width: w - 6, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 6
        let f = NSTextField(frame: NSRect(x: n.minX - 2, y: n.minY - 2, width: w, height: max(h, lineHeight + 6)))
        f.isEditable = false
        f.isSelectable = true
        f.isBordered = false
        f.drawsBackground = true
        f.backgroundColor = tm.background
        f.cell?.wraps = true
        f.cell?.isScrollable = false
        f.cell?.lineBreakMode = .byWordWrapping
        f.attributedStringValue = text
        f.wantsLayer = true
        f.layer?.cornerRadius = 3
        f.layer?.borderWidth = 1
        f.layer?.borderColor = tm.separator.cgColor
        addSubview(f)
        nameOverlay = f
    }


    private func scheduleTiles() {
        if tilesScheduled { return }
        tilesScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            s.tilesScheduled = false
            s.updateTiles()
        }
    }

    private func updateTiles() {
        setUpLayers()
        guard let root = layer else { return }
        let tm = ThemeManager.shared
        themeSig = "\(tm.text.hashValue),\(tm.background.hashValue),\(tm.selection.hashValue),\(tm.smallFont.pointSize),\(glassBehind)"
        let scale = window?.backingScaleFactor ?? 1
        let c = columns
        let vis = visibleRect
        let rowH = cellHeight + pad
        var nowWanted = Set<String>()
        var keep = Set<Int>()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !entries.isEmpty && vis.height > 0 {
            let margin = vis.height / 2
            let firstRow = max(0, Int((vis.minY - margin - pad) / rowH))
            let lastRow = Int((vis.maxY + margin - pad) / rowH)
            let visFirst = max(0, Int((vis.minY - pad) / rowH)), visLast = Int((vis.maxY - pad) / rowH)
            let from = min(entries.count, firstRow * c), to = min(entries.count, (lastRow + 1) * c)
            // Pictures in view are asked for first, then the half screens around them.
            let order = (from..<to).sorted { a, b in
                let ra = a / c, rb = b / c
                let ia = ra >= visFirst && ra <= visLast, ib = rb >= visFirst && rb <= visLast
                return ia != ib ? ia : a < b
            }
            // The details (stars, colours, camera) are read in the same order (PhotoFactsStore).
            if photoMode {
                let vf = min(entries.count, visFirst * c), vt = min(entries.count, (visLast + 1) * c)
                let shown = vf < vt ? entries[vf..<vt].map { $0.path } : []
                if shown != lastOnScreen { lastOnScreen = shown; PhotoFactsStore.shared.setOnScreen(shown) }
            }
            for i in order {
                keep.insert(i)
                let e = entries[i]
                let k = key(e)
                let thumb = ThumbnailGrid.cache.object(forKey: NSString(string: k))
                if thumb == nil && e.kind == .file && ThumbTrack.hasThumbnail(e.name) {
                    nowWanted.insert(k)
                    request(e, key: k)
                }
                let r = rect(of: i)
                let t: Tile
                if let old = tiles[i] { t = old } else {
                    t = spare.popLast() ?? Tile()
                    t.captionKey = nil; t.pictureKey = nil
                    if t.superlayer !== root {
                        if let ol = overlay?.layer { root.insertSublayer(t, below: ol) } else { root.addSublayer(t) }
                    }
                    t.isHidden = false
                    tiles[i] = t
                }
                if t.frame != r { t.frame = r }
                if t.contentsScale != scale { t.contentsScale = scale; t.picture.contentsScale = scale }
                // Caption, badges, selection: one bitmap, drawn again only when it changes.
                let ck = NSString(string: cellKey(i, e, thumbKey: k, hasImage: false) + "|cap|\(scale)|\(r.width)x\(r.height)")
                if t.captionKey != ck {
                    var box = ThumbnailGrid.cellCache.object(forKey: ck)
                    if box == nil, let img = renderCell(i, size: r.size, scale: scale) {
                        box = CGImageBox(img)
                        ThumbnailGrid.cellCache.setObject(box!, forKey: ck, cost: img.width * img.height * 4)
                    }
                    t.contents = box?.image
                    t.captionKey = ck
                }
                // The picture (or the file's icon).
                let box = NSRect(x: 8, y: 6, width: thumbSize, height: thumbSize)
                let trash = Finish.depth > 0 && facts[e.path]?.shownColorClass == 8
                let pk = (thumb != nil ? k : "icon|" + e.path) + "|\(thumbSize)|\(trash)|\(Finish.depth)"
                if t.pictureKey != pk {
                    if let img = thumb {
                        // alpha.109 (user: a turned picture showed squeezed into its old shape): the frame follows
                        // the pixels actually shown, not the image's stated size
                        let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
                        t.picture.contents = cg
                        t.picture.frame = fit(cg.map { NSSize(width: $0.width, height: $0.height) } ?? img.size, in: box)
                        t.picture.opacity = trash ? Float(1 - 0.45 * Finish.depth) : 1
                        if Finish.depth > 0 {
                            t.picture.shadowColor = NSColor.black.cgColor
                            t.picture.shadowOpacity = Float(min(0.85, 0.85 * Finish.depth))
                            t.picture.shadowRadius = 6 * Finish.depth
                            t.picture.shadowOffset = CGSize(width: 0, height: 4 * Finish.depth)
                            t.picture.shadowPath = CGPath(rect: CGRect(origin: .zero, size: t.picture.frame.size), transform: nil)
                        } else {
                            t.picture.shadowOpacity = 0
                        }
                    } else {
                        let icon = IconCache.shared.icon(for: e)
                        let sz = min(box.width, box.height) * 0.6
                        var ir = NSRect(x: 0, y: 0, width: sz, height: sz)
                        t.picture.contents = icon.cgImage(forProposedRect: &ir, context: nil, hints: nil)
                        t.picture.frame = NSRect(x: box.midX - sz / 2, y: box.midY - sz / 2, width: sz, height: sz)
                        t.picture.opacity = 0.85
                        t.picture.shadowOpacity = 0
                    }
                    t.pictureKey = pk
                }
                t.setSpinning(MetaPending.shared.contains(e.path), in: NSRect(x: 8, y: 6, width: thumbSize, height: thumbSize))
            }
        }
        for (i, t) in tiles where !keep.contains(i) {
            t.setSpinning(false, in: .zero)
            t.isHidden = true
            t.contents = nil
            t.picture.contents = nil
            spare.append(t)
            tiles.removeValue(forKey: i)
        }
        if !entries.isEmpty && !trackStarted { startBackgroundTrack() }
        if spare.count > 200 {
            for t in spare.dropFirst(200) { t.removeFromSuperlayer() }
            spare = Array(spare.prefix(200))
        }
        CATransaction.commit()
        wantedLock.lock()
        wanted = nowWanted
        wantedLock.unlock()
    }

    /// One cell into a bitmap at the screen's pixel size (nil: drawn directly instead).
    private func renderCell(_ i: Int, size: NSSize, scale: CGFloat) -> CGImage? {
        let pw = Int(ceil(size.width * scale)), ph = Int(ceil(size.height * scale))
        guard pw > 0, ph > 0,
            let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        let g = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        drawCell(i, in: NSRect(origin: .zero, size: size), picture: false)   // the picture is its own layer
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// alpha.96 (user): a name too long for its place is shortened in the middle, so its end and the
    /// extension always show ("DSC_12…4567.NEF"), however small the thumbnails. Remembered per size.
    private var fittedNames: [String: String] = [:]
    private func fittedName(_ name: String, _ size: NSSize, _ attrs: [AttrKey: Any]) -> String {
        let key = "\(Int(size.width))x\(Int(size.height))|" + name
        if let f = fittedNames[key] { return f }
        func fits(_ t: String) -> Bool {
            let b = NSAttributedString(string: t, attributes: attrs).boundingRect(with: NSSize(width: size.width, height: 10_000), options: [.usesLineFragmentOrigin])
            return ceil(b.height) <= size.height + 0.5
        }
        var out = name
        if !fits(name) {
            let chars = Array(name)
            let ext = (name as NSString).pathExtension
            // keep the extension and up to 4 characters before it; take from the start as many as fit
            let tailLen = min(chars.count - 1, ext.isEmpty ? 4 : ext.count + 1 + min(4, max(0, chars.count - ext.count - 2)))
            let tail = String(chars.suffix(tailLen))
            var lo = 0, hi = max(0, chars.count - tailLen - 1)
            out = "\u{2026}" + tail
            while lo <= hi {
                let mid = (lo + hi) / 2
                let t = String(chars.prefix(mid)) + "\u{2026}" + tail
                if fits(t) { out = t; lo = mid + 1 } else { hi = mid - 1 }
            }
            if !fits(out) {                       // very small: as much of the end as fits
                var t = tail
                while t.count > 1 && !fits("\u{2026}" + t) { t.removeFirst() }
                out = "\u{2026}" + t
            }
        }
        if fittedNames.count > 20_000 { fittedNames.removeAll() }
        fittedNames[key] = out
        return out
    }

    /// Draws cell `i` with its top-left at `r.origin` (in the view, or in a cell bitmap).
    private func drawCell(_ i: Int, in r0: NSRect, picture: Bool = true) {
        let tm = ThemeManager.shared
        let e = entries[i]
        let r = r0
        let nameStyle = NSMutableParagraphStyle()
        nameStyle.alignment = .center
        nameStyle.lineBreakMode = .byWordWrapping
        let nameAttrs: [AttrKey: Any] = [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.text, AttrKey.paragraphStyle: nameStyle]
        let badgeAttrs: [AttrKey: Any] = [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.secondaryText, AttrKey.paragraphStyle: nameStyle]
        if selection.contains(i) {
            tm.selection.setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            // 0.16 Glow: an accent outline that glows softly.
            if Finish.glow > 0, let g = Finish.glowShadow(tm.accent, radius: 10) {
                NSGraphicsContext.saveGraphicsState()
                g.set()
                tm.accent.withAlphaComponent(0.7 * Finish.glow).setStroke()
                let o = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
                o.lineWidth = 1
                o.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        let box = NSRect(x: r.minX + 8, y: r.minY + 6, width: thumbSize, height: thumbSize)
        if !picture {
            // PhotoLab tiles: the picture layer goes here.
        } else if let img = ThumbnailGrid.cache.object(forKey: NSString(string: key(e))) {
            // 0.16 Depth: a soft shadow under the picture; colour class 8 (Trash) faded.
            let shadow = Finish.thumbShadow(flipped: true)
            if let sh = shadow { NSGraphicsContext.saveGraphicsState(); sh.set() }
            let trash = Finish.depth > 0 && facts[e.path]?.shownColorClass == 8
            NSGraphicsContext.current?.imageInterpolation = .high
            img.draw(in: fit(img.size, in: box), from: .zero, operation: .sourceOver, fraction: trash ? 1 - 0.45 * Finish.depth : 1, respectFlipped: true, hints: nil)
            if shadow != nil { NSGraphicsContext.restoreGraphicsState() }
        } else {
            let icon = IconCache.shared.icon(for: e)
            let s = min(box.width, box.height) * 0.6
            icon.draw(in: NSRect(x: box.midX - s / 2, y: box.midY - s / 2, width: s, height: s), from: .zero,
                      operation: .sourceOver, fraction: 0.85, respectFlipped: true, hints: nil)
        }
        let nameRect = self.nameRect(cell: r, box: box)
        let nameStr = NSAttributedString(string: fittedName(e.name, nameRect.size, nameAttrs), attributes: nameAttrs)
        nameStr.draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        if photoMode {
            drawSheetCaption(i, e, r, nameRect: nameRect, badgeAttrs: badgeAttrs)
            return
        }
        var badges: [String] = []
        if let t = twinBadges[e.path] { badges.append(t) }
        if let t = GoodbyeExampleStore.badge(e.path) { badges.append(t) }          // alpha.172
        if let f = facts[e.path] {
            if let rt = f.rating, rt != 0 { badges.append(rt < 0 ? "Rejected" : String(repeating: "\u{2605}", count: min(rt, 5))) }
            // alpha.90: the Label only when it is not just the class's name (Photo Mechanic writes that).
            if let l = f.label, !l.isEmpty, MetaPlan.colorClass(forLabel: l) == nil { badges.append(l) }
            // Photo Mechanic colour class: a coloured square at the top left, and its name.
            if let cc = f.shownColorClass, let col = Prefs.colorClassColor(cc) {
                col.setFill()
                let glow = Finish.glowShadow(col)
                if let g = glow { NSGraphicsContext.saveGraphicsState(); g.set() }
                NSBezierPath(roundedRect: NSRect(x: r.minX + 6, y: r.minY + 6, width: 12, height: 12), xRadius: 3, yRadius: 3).fill()
                if glow != nil { NSGraphicsContext.restoreGraphicsState() }
                badges.append(Prefs.colorClassNames[cc - 1])
            }
        }
        if sidecarPaths.contains(e.path) { badges.append("XMP") }
        if ElvisCatalog.isElvis(e.path) { badges += ElvisCatalog.shared.badges(e.path) }   // alpha.134
        if let root = folderRoot {
            let parent = Paths.parent(e.path)
            let rel = parent == root ? "" : String(parent.dropFirst(root.count).drop(while: { $0 == "/" }))
            badges.insert(rel.isEmpty ? "\u{2302} top" : "\u{25B8} " + rel, at: 0)
        }
        if !badges.isEmpty {
            let used = nameStr.boundingRect(with: nameRect.size, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            let br = NSRect(x: r.minX + 4, y: nameRect.minY + min(nameRect.height, ceil(used.height)) + 1, width: r.width - 8, height: lineHeight)
            NSString(string: badges.joined(separator: "  ")).draw(in: br, withAttributes: badgeAttrs)
        }
        ThumbnailGrid.drawTagDots(TagCache.shared.colors(e.path), in: r)
    }

    /// PhotoLab (P17): Photography mode caption - metadata rows, badges, and the star row on the colour
    /// class band (PhotoLab 1's tiles). Stars can be clicked.
    private func drawSheetCaption(_ i: Int, _ e: FileEntry, _ r: NSRect, nameRect: NSRect, badgeAttrs: [AttrKey: Any]) {
        let tm = ThemeManager.shared
        let f = facts[e.path]
        var y = nameRect.maxY + 1
        let rowAttrs: [AttrKey: Any] = [.font: tm.smallFont, .foregroundColor: tm.secondaryText, .paragraphStyle: {
            let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakMode = .byTruncatingTail; return p }()]
        for id in ThumbnailGrid.sheetRows {
            let t = rowText(id, e, f)
            if !t.isEmpty { NSString(string: t).draw(in: NSRect(x: r.minX + 4, y: y, width: r.width - 8, height: lineHeight), withAttributes: rowAttrs) }
            y += lineHeight
        }
        var badges: [String] = []
        if let t = twinBadges[e.path] { badges.append(t) }
        if let t = GoodbyeExampleStore.badge(e.path) { badges.append(t) }          // alpha.172
        if let l = f?.label, !l.isEmpty, f?.shownColorClass == nil { badges.append(l) }
        if sidecarPaths.contains(e.path) { badges.append("XMP") }
        if ElvisCatalog.isElvis(e.path) { badges += ElvisCatalog.shared.badges(e.path) }   // alpha.134
        if let root = folderRoot {
            let parent = Paths.parent(e.path)
            let rel = parent == root ? "" : String(parent.dropFirst(root.count).drop(while: { $0 == "/" }))
            badges.insert(rel.isEmpty ? "\u{2302} top" : "\u{25B8} " + rel, at: 0)
        }
        if !badges.isEmpty {
            NSString(string: badges.joined(separator: "  ")).draw(in: NSRect(x: r.minX + 4, y: y, width: r.width - 8, height: lineHeight), withAttributes: badgeAttrs)
        }
        // Finder tag dot (top right), as before.
        ThumbnailGrid.drawTagDots(TagCache.shared.colors(e.path), in: r)
        guard e.kind == .file, PhotoFormats.isImage(e.name) else { return }
        // The star row: on the colour class's colour (the whole band - easy to see), its name at the right.
        let sr = starRect(cell: r)
        var textColor = tm.text
        if let cc = f?.shownColorClass, let col = Prefs.colorClassColor(cc) {
            col.setFill()
            NSBezierPath(roundedRect: sr, xRadius: 4, yRadius: 4).fill()
            textColor = col.brightnessComponentSafe > 0.62 ? NSColor.black : NSColor.white
            // Also a small square at the top left, as Find had it.
            NSBezierPath(roundedRect: NSRect(x: r.minX + 6, y: r.minY + 6, width: 12, height: 12), xRadius: 3, yRadius: 3).fill()
        } else {
            tm.text.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: sr, xRadius: 4, yRadius: 4).fill()
        }
        let rating = f?.rating ?? 0
        let w: CGFloat = 16
        let left = sr.midX - w * 2.5
        let starFont = NSFont.systemFont(ofSize: max(11, lineHeight - 1))
        if rating < 0 {
            let s = NSAttributedString(string: "\u{2715} Rejected", attributes: [.font: tm.smallFont, .foregroundColor: textColor])
            let sz = s.size()
            s.draw(at: NSPoint(x: sr.midX - sz.width / 2, y: sr.midY - sz.height / 2))
        } else {
            for k in 1...5 {
                let on = k <= rating
                let s = NSAttributedString(string: on ? "\u{2605}" : "\u{2606}",
                                           attributes: [.font: starFont, .foregroundColor: on ? textColor : textColor.withAlphaComponent(0.45)])
                let sz = s.size()
                s.draw(at: NSPoint(x: left + CGFloat(k - 1) * w + (w - sz.width) / 2, y: sr.midY - sz.height / 2))
            }
        }
    }

    /// 0.18.10: "NEF+JPG" etc. for pictures whose JPEG twin is hidden in Photography Mode.
    var twinBadges: [String: String] = [:]

    fileprivate func drawOverlays() {
        let tm = ThemeManager.shared
        if let r = bandRect, r.width > 0 || r.height > 0 {
            tm.accent.withAlphaComponent(0.15).setFill()
            r.fill()
            tm.accent.setStroke()
            let b = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
            b.lineWidth = 1
            b.stroke()
        }
        if let i = dropIndex, i < entries.count {
            tm.accent.setStroke()
            let b = NSBezierPath(roundedRect: rect(of: i).insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
            b.lineWidth = 3
            b.stroke()
        } else if dropOnAll {
            tm.accent.setStroke()
            let b = NSBezierPath(rect: visibleRect.insetBy(dx: 2, dy: 2))
            b.lineWidth = 3
            b.stroke()
        }
        if chooser { drawChooser(tm) }
    }

    /// alpha.88: the two drop areas.
    private func drawChooser(_ tm: ThemeManager) {
        tm.background.withAlphaComponent(0.6).setFill()
        visibleRect.fill()
        let rects = chooserRects()
        let titles = rects.count == 1 ? ["Open in Contact Sheet"] : ["Copy / Move here", "Open in Contact Sheet"]
        let hints = rects.count == 1 ? ["in a new tab"]
            : [chooserCopyOp.isEmpty ? "can't be dropped into this folder" : chooserCopyOp == .move ? "moves the items into this folder" : "copies the items into this folder",
               "folders in a new tab; a file: its folder, the file selected"]
        let zones = rects.count == 1 ? [1] : [0, 1]
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        for (k, r) in rects.enumerated() {
            let hot = chooserZone == zones[k]
            let b = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
            tm.accent.withAlphaComponent(hot ? 0.35 : 0.1).setFill()
            b.fill()
            tm.accent.withAlphaComponent(hot ? 1 : 0.6).setStroke()
            b.lineWidth = hot ? 3 : 2
            if !hot { b.setLineDash([8, 6], count: 2, phase: 0) }
            b.stroke()
            let title = NSAttributedString(string: titles[k], attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold),
                                                                            .foregroundColor: tm.text, .paragraphStyle: para])
            let hint = NSAttributedString(string: hints[k], attributes: [.font: NSFont.systemFont(ofSize: 12),
                                                                         .foregroundColor: tm.secondaryText, .paragraphStyle: para])
            let th = title.boundingRect(with: NSSize(width: r.width - 24, height: 200), options: [.usesLineFragmentOrigin]).height
            let hh = hint.boundingRect(with: NSSize(width: r.width - 24, height: 200), options: [.usesLineFragmentOrigin]).height
            let top = r.midY - (th + 6 + hh) / 2
            title.draw(with: NSRect(x: r.minX + 12, y: top, width: r.width - 24, height: th), options: [.usesLineFragmentOrigin])
            hint.draw(with: NSRect(x: r.minX + 12, y: top + th + 6, width: r.width - 24, height: hh), options: [.usesLineFragmentOrigin])
        }
    }

    private func nameRect(cell r: NSRect, box: NSRect) -> NSRect {
        return NSRect(x: r.minX + 4, y: box.maxY + 4, width: r.width - 8, height: lineHeight * (photoMode ? 2 : 3))
    }

    /// Where an item's name is drawn (for renaming in place).
    func nameRect(forPath p: String) -> NSRect? {
        guard let i = indexByPath[p], i < entries.count else { return nil }
        scrollTo(i)
        let r = rect(of: i)
        let box = NSRect(x: r.minX + 8, y: r.minY + 6, width: thumbSize, height: thumbSize)
        let n = nameRect(cell: r, box: box)
        let h = max(20, ThemeManager.shared.font.pointSize + 9)
        return NSRect(x: r.minX - 10, y: n.minY, width: r.width + 20, height: h)
    }

    private func fit(_ s: NSSize, in box: NSRect) -> NSRect {
        if s.width <= 0 || s.height <= 0 { return box }
        let k = min(box.width / s.width, box.height / s.height)
        let w = s.width * k, h = s.height * k
        return NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    /// alpha.62: the other PhotoLabs were asked for this folder's thumbnails (once per listing).
    private var labAsked = false

    private func request(_ e: FileEntry, key k: String) {
        if pending.contains(k) || ThumbnailGrid.failures.contains(k) { return }
        pending.insert(k)
        let px = pixelBucket
        if !labAsked {
            labAsked = true
            LabThumbs.shared.prepare(entries, px: px)
        }
        let path = e.path, name = e.name
        let size = e.size, modified = e.modified
        // alpha.77: files only Quick Look can draw go straight to the slow lane.
        if ThumbTrack.lane(name) == .slow {
            requestSlow(path: path, size: size, modified: modified, px: px, key: k)
            return
        }
        queue.addOperation { [weak self] in
            guard let s = self else { return }
            s.wantedLock.lock()
            let still = s.wanted.contains(k) || s.wanted.isEmpty
            s.wantedLock.unlock()
            if !still {
                DispatchQueue.main.async { s.pending.remove(k) }
                return
            }
            let cg = ImageMeta.thumbnail(path: path, maxPixels: px, size: size, modified: modified, way: .own)
            DispatchQueue.main.async {
                if let cg = cg {
                    s.pending.remove(k)
                    s.show(cg, path: path, key: k)
                } else if ThumbTrack.quickLookAfterOwn(name: name, size: size) {
                    s.requestSlow(path: path, size: size, modified: modified, px: px, key: k)   // stays pending
                } else {
                    s.pending.remove(k)
                }
            }
        }
    }

    /// alpha.77: Quick Look's thumbnail on the slow lane (one at a time for the app, below the pictures).
    /// Skipped when the picture left the screen or the folder changed meanwhile; remembered when it fails.
    private func requestSlow(path: String, size: Int64, modified: Double, px: Int, key k: String) {
        wantedLock.lock(); let gen = listGen; wantedLock.unlock()
        ThumbnailGrid.slowLane.addOperation { [weak self] in
            guard let s = self else { return }
            s.wantedLock.lock()
            let still = s.listGen == gen && (s.wanted.contains(k) || s.wanted.isEmpty)
            s.wantedLock.unlock()
            if !still {
                DispatchQueue.main.async { s.pending.remove(k) }
                return
            }
            let cg = ImageMeta.thumbnail(path: path, maxPixels: px, size: size, modified: modified, way: .quickLook)
            if cg == nil { ThumbnailGrid.failures.add(k) }
            DispatchQueue.main.async {
                s.pending.remove(k)
                if let cg = cg { s.show(cg, path: path, key: k) }
            }
        }
    }

    /// A finished thumbnail into memory and onto its tile (main thread).
    private func show(_ cg: CGImage, path: String, key k: String) {
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        ThumbnailGrid.cache.setObject(img, forKey: NSString(string: k))
        ThumbnailGrid.latestKey[path] = k
        if ThumbnailGrid.latestKey.count > 5000 { ThumbnailGrid.latestKey.removeAll() }
        if let i = indexByPath[path], i < entries.count { setNeedsDisplay(rect(of: i)) }
    }

    // MARK: Mouse

    // Click the name of the only selected item again: rename after a pause (never on double-click).
    private var clickRenameIndex = -1

    private func cancelClickRename() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(clickRenameFired), object: nil)
        clickRenameIndex = -1
    }

    @objc private func clickRenameFired() {
        let i = clickRenameIndex
        clickRenameIndex = -1
        guard i >= 0, !dragStarted, NSEvent.pressedMouseButtons & 1 == 0, selection == IndexSet(integer: i), window?.firstResponder === self else { return }
        onRename?()
    }

    private func resetMouse() {
        downPoint = nil
        downEvent = nil
        downIndex = nil
        collapseOnUp = nil
        dragStarted = false
        bandStart = nil
        cmdPaintFrom = nil
        cmdPainting = false
        cmdPaintLast = nil
        if bandRect != nil {
            bandRect = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        cancelClickRename()
        resetMouse()
        hideNameOverlay()
        nameOverlayOnUp = nil
        let wasFirst = window?.firstResponder === self
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        downEvent = event
        downIndex = index(at: p)
        // PhotoLab: a click on a star rates that picture (the same star again: no rating).
        if event.clickCount == 1, let i = index(at: p), let k = star(at: p, cell: i) {
            let current = facts[entries[i].path]?.rating ?? 0
            if selection != IndexSet(integer: i) { selection = IndexSet(integer: i); anchor = i; cursor = i; changed() }
            onRateOne?(i, k == current ? 0 : k)
            resetMouse()
            return
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option, let i = index(at: p),
            onOptionClick?(entries[i]) == true {
            resetMouse()
            return
        }
        if event.clickCount == 1, let i = index(at: p), event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            let r = rect(of: i)
            let box = NSRect(x: r.minX + 8, y: r.minY + 6, width: thumbSize, height: thumbSize)
            if nameRect(cell: r, box: box).insetBy(dx: 0, dy: -2).contains(p) {
                // the name of the one selected picture, clicked again: rename (as before; not in Elvis or Archives)
                if wasFirst, selection == IndexSet(integer: i), !VirtualPlaces.isVirtual(entries[i].path) {
                    clickRenameIndex = i
                    perform(#selector(clickRenameFired), with: nil, afterDelay: FileTableView.clickRenameDelay)
                    return
                }
                nameOverlayOnUp = i           // alpha.146: otherwise the whole name, when the mouse comes up (not a drag)
            }
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let i = index(at: p) else {
            // Empty space: start a selection rectangle (Command or Shift adds to the selection).
            bandStart = p
            bandBase = flags.contains(.command) || flags.contains(.shift) ? selection : IndexSet()
            if selection != bandBase { selection = bandBase; changed() }
            return
        }
        if event.clickCount == 2 {
            resetMouse()
            onOpen?(entries[i])
            return
        }
        if flags.contains(.command) {
            // alpha.96 (user): Cmd and a drag from here paints the selection (see cmdPaintFrom)
            cmdPaintFrom = i
            if selection.contains(i) { selection.remove(i) } else { selection.insert(i) }
            anchor = i; cursor = anchor
        } else if flags.contains(.shift), let a = anchor {
            selection = IndexSet(integersIn: min(a, i)...max(a, i))
            cursor = i
        } else if selection.contains(i) {
            collapseOnUp = selection.count > 1 ? i : nil
            anchor = i; cursor = anchor
        } else {
            selection = IndexSet(integer: i)
            anchor = i; cursor = anchor
        }
        changed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let p = convert(event.locationInWindow, from: nil)
        if let b = bandStart {
            let r = NSRect(x: min(b.x, p.x), y: min(b.y, p.y), width: abs(p.x - b.x), height: abs(p.y - b.y))
            bandRect = r
            var s = bandBase
            for i in indices(in: r) { s.insert(i) }
            if s != selection {
                selection = s
                if let f = s.first { anchor = f; cursor = anchor }
                changed()
            } else {
                needsDisplay = true
            }
            _ = autoscroll(with: event)
            return
        }
        if cmdPainting {
            // every thumbnail under the path since the last event (fast moves skip none)
            let from = cmdPaintLast ?? p
            let steps = max(1, Int(hypot(p.x - from.x, p.y - from.y) / 8))
            var s = selection
            for k in 0...steps {
                let t = CGFloat(k) / CGFloat(steps)
                if let i = index(at: NSPoint(x: from.x + (p.x - from.x) * t, y: from.y + (p.y - from.y) * t)) { s.insert(i) }
            }
            cmdPaintLast = p
            if s != selection {
                selection = s
                if let i = index(at: p) { cursor = i }
                changed()
            }
            _ = autoscroll(with: event)
            return
        }
        if dragStarted || downIndex == nil { return }
        if hypot(p.x - start.x, p.y - start.y) < 4 { return }
        if let i = cmdPaintFrom {
            // Cmd-drag from a thumbnail: paint (no file drag, no box); the one pressed on is in it too
            cmdPaintFrom = nil
            cmdPainting = true
            cmdPaintLast = start
            if !selection.contains(i), i < entries.count { selection.insert(i); changed() }
            mouseDragged(with: event)
            return
        }
        guard let ev = downEvent else { return }
        dragStarted = true
        collapseOnUp = nil
        cancelClickRename()
        beginFileDrag(event: ev, at: start)
    }

    override func mouseUp(with event: NSEvent) {
        if let i = collapseOnUp, !dragStarted, i < entries.count {
            selection = IndexSet(integer: i)
            anchor = i; cursor = anchor
            changed()
        }
        let overlay = dragStarted ? nil : nameOverlayOnUp
        nameOverlayOnUp = nil
        resetMouse()
        if let i = overlay { showNameOverlay(i) }
    }

    /// Items whose cell touches `r`.
    private func indices(in r: NSRect) -> [Int] {
        if entries.isEmpty { return [] }
        let c = columns
        let firstRow = max(0, Int((r.minY - pad) / (cellHeight + pad)))
        let lastRow = max(firstRow, Int((r.maxY - pad) / (cellHeight + pad)))
        var out: [Int] = []
        for row in firstRow...lastRow {
            for col in 0..<c {
                let i = row * c + col
                if i >= entries.count { return out }
                if rect(of: i).intersects(r) { out.append(i) }
            }
        }
        return out
    }

    // MARK: Dragging files out

    private func beginFileDrag(event: NSEvent, at start: NSPoint) {
        let idx = Array(selection).filter { $0 < entries.count }
        if idx.isEmpty { return }
        if idx.contains(where: { VirtualPlaces.isVirtual(entries[$0].path) }) {   // alpha.22 Archives: not files
            // alpha.141: Elvis assets drag as themselves (downloaded on a folder, added on a collection - asked first)
            let writers = idx.compactMap { ElvisDrag.writer(entries[$0].path) }
            guard writers.count == idx.count else { return }
            let visible = visibleRect
            let els: [NSDraggingItem] = zip(idx, writers).enumerated().map { (n, pair) in
                let item = NSDraggingItem(pasteboardWriter: pair.1)
                let r = rect(of: pair.0)
                if n < 20 && visible.intersects(r), let img = ThumbnailGrid.cache.object(forKey: NSString(string: key(entries[pair.0]))) {
                    item.setDraggingFrame(fit(img.size, in: NSRect(x: r.minX + 8, y: r.minY + 6, width: thumbSize, height: thumbSize)), contents: img)
                } else {
                    item.setDraggingFrame(NSRect(x: start.x - 16, y: start.y - 16, width: 32, height: 32), contents: nil)
                }
                return item
            }
            FileDrag.photoDrag = nil
            App.log.info("DRAG \(els.count) Elvis asset(s) from the contact sheet")
            _ = beginDraggingSession(with: els, event: event, source: self)
            return
        }
        var items: [NSDraggingItem] = []
        let visible = visibleRect
        let big = idx.count >= FileDrag.bigDragFrom       // alpha.97b: one stack picture with the count
        if big { items = [FileDrag.bigDragItem(idx.map { entries[$0].path }, at: start)] }
        for (n, i) in idx.enumerated() where !big {
            let e = entries[i]
            let item = NSDraggingItem(pasteboardWriter: NSURL(fileURLWithPath: e.path))
            let r = rect(of: i)
            let box = NSRect(x: r.minX + 8, y: r.minY + 6, width: thumbSize, height: thumbSize)
            // alpha.96 (user: big selections were slow to start dragging): a picture for the first 20 on screen
            // only - no icon looked up and no image made for the rest (the drag shows how many go)
            if n < 20 && visible.intersects(r) {
                let img = ThumbnailGrid.cache.object(forKey: NSString(string: key(e))) ?? IconCache.shared.icon(for: e)
                item.setDraggingFrame(fit(img.size, in: box), contents: img)
            } else {
                item.setDraggingFrame(NSRect(x: start.x - 16, y: start.y - 16, width: 32, height: 32), contents: nil)
            }
            items.append(item)
        }
        // alpha.131: the whole pictures go along only when the Contact Sheet combines them (Settings).
        FileDrag.photoDrag = photoMode && Prefs.hideJPEGTwins ? Set(idx.map { entries[$0].path }) : nil
        FileDrag.photoDragFolders = photoMode ? (onFolderNames?() ?? [:]) : [:]
        App.log.info("DRAG \(items.count) item(s) from the contact sheet" + (photoMode ? " (XMP sidecars go along)" : ""))
        let t0 = Date()
        let session = beginDraggingSession(with: items, event: event, source: self)
        if big { FileDrag.addRest(session.draggingPasteboard, idx.map { entries[$0].path }) }
        else { FileDrag.addFilenames(session.draggingPasteboard, idx.map { entries[$0].path }) }
        App.log.info("DRAG-T \(idx.count) item(s) on the pasteboard in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    }

    // MARK: Dropping files in

    private func setDrop(_ i: Int?, all: Bool) {
        if i == dropIndex && all == dropOnAll { return }
        dropIndex = i
        dropOnAll = all
        needsDisplay = true
    }

    private func dragSource(_ info: NSDraggingInfo) -> Any? {
        #if swift(>=4.2)
        return info.draggingSource
        #else
        return info.draggingSource()
        #endif
    }

    /// Folders from the combo window's tree (its own drag type).
    private func comboFolders(_ info: NSDraggingInfo) -> [String] {
        let pb = FileDrag.pasteboard(info)
        guard let items = pb.pasteboardItems else { return [] }
        return items.compactMap { $0.string(forType: ComboSidebar.folderType) }
    }

    private func setChooser(_ on: Bool, zone: Int?) {
        if on == chooser && zone == chooserZone { return }
        chooser = on
        chooserZone = on ? zone : nil
        needsDisplay = true
    }

    /// The two drop areas (one when only Open is offered), in the visible part of the sheet.
    private func chooserRects() -> [NSRect] {
        let v = visibleRect.insetBy(dx: 16, dy: 16)
        if openOnly?() == true { return [v] }
        let gap: CGFloat = 16
        let w = (v.width - gap) / 2
        return [NSRect(x: v.minX, y: v.minY, width: w, height: v.height),
                NSRect(x: v.minX + w + gap, y: v.minY, width: w, height: v.height)]
    }

    private func chooserZone(at p: NSPoint) -> Int? {
        let r = chooserRects()
        if r.count == 1 { return r[0].contains(p) ? 1 : nil }
        return r[0].contains(p) ? 0 : r[1].contains(p) ? 1 : nil
    }

    private func updateDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        if CommDrag.item(info) != nil {           // alpha.84: Comm path - the whole pane, to go there
            setChooser(false, zone: nil)
            setDrop(nil, all: onGoTo != nil)
            return onGoTo != nil ? .generic : []
        }
        // From the combo tree: opened, nothing else (alpha.106: whatever offersOpen says).
        if onOpenDrop != nil && !comboFolders(info).isEmpty {
            setChooser(false, zone: nil)
            setDrop(nil, all: true)
            return .generic
        }
        if onOpenDrop != nil && offersOpen?() == true {
            let mods = NSEvent.modifierFlags.intersection([.option, .command, .control])
            let fromHere = (dragSource(info) as? ThumbnailGrid) === self
            if mods.isEmpty && !fromHere && !FileDrag.paths(info).isEmpty {
                setDrop(nil, all: false)
                let p = convert(FileDrag.location(info), from: nil)
                let zone = chooserZone(at: p)
                let op: NSDragOperation = openOnly?() == true ? [] : dropFolder?().map { FileDrag.operation(info, sources: FileDrag.paths(info), dest: $0) } ?? []
                if op != chooserCopyOp { chooserCopyOp = op; needsDisplay = true }
                setChooser(true, zone: zone)
                if zone == 1 { return .generic }
                return zone == 0 ? op : []
            }
            setChooser(false, zone: nil)
        }
        let p = convert(FileDrag.location(info), from: nil)
        let sources = FileDrag.paths(info)
        var dest: String? = nil
        var onItem: Int? = nil
        if let i = index(at: p), FileDrag.isDropFolder(entries[i]), !sources.contains(entries[i].path) {
            dest = entries[i].path
            onItem = i
        } else {
            dest = dropFolder?()
        }
        guard let d = dest else {
            setDrop(nil, all: false)
            return []
        }
        let op = FileDrag.operation(info, sources: sources, dest: d)
        setDrop(op.isEmpty ? nil : onItem, all: !op.isEmpty && onItem == nil)
        return op
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return updateDrop(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return updateDrop(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDrop(nil, all: false)
        setChooser(false, zone: nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let c = CommDrag.item(sender) {
            setDrop(nil, all: false)
            guard let go = onGoTo else { return false }
            DispatchQueue.main.async { go(c.path, c.isDir) }
            return true
        }
        if let open = onOpenDrop, !comboFolders(sender).isEmpty {
            let tree = comboFolders(sender)
            setDrop(nil, all: false)
            DispatchQueue.main.async { open(tree) }
            return true
        }
        if let open = onOpenDrop, offersOpen?() == true {
            let op = updateDrop(sender)
            if chooser {
                let zone = chooserZone
                setChooser(false, zone: nil)
                let paths = FileDrag.paths(sender)
                if zone == 1 {
                    DispatchQueue.main.async { open(paths) }
                    return true
                }
                guard zone == 0, let d = dropFolder?(), !op.isEmpty else { return false }
                onDrop?(paths, d, op == .move)
                return true
            }
        }
        let op = updateDrop(sender)
        let dest: String?
        if let i = dropIndex, i < entries.count { dest = entries[i].path } else { dest = dropOnAll ? dropFolder?() : nil }
        setDrop(nil, all: false)
        guard let d = dest, !op.isEmpty else { return false }
        onDrop?(FileDrag.paths(sender), d, op == .move)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        setDrop(nil, all: false)
        setChooser(false, zone: nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        cancelClickRename()
        let p = convert(event.locationInWindow, from: nil)
        if let i = index(at: p) {
            if !selection.contains(i) { selection = IndexSet(integer: i); anchor = i; cursor = anchor; changed() }
        } else if !selection.isEmpty {
            selection = IndexSet()
            changed()
        }
        return contextMenu?()
    }

    private func changed() {
        needsDisplay = true
        onSelectionChanged?(selectedPaths)
    }

    // MARK: Keyboard

    /// 0.14: Cmd + 0-8 sets the Photo Mechanic colour class in Photography mode (before the menus see
    /// it, so Cmd-1/2/3 change views everywhere else).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, photoDigit(event) { return true }
        // alpha.73 (user): Cmd-[ / Cmd-] turn the selected pictures left / right in the Contact Sheet (before
        // the Go menu sees them; in list view they stay Back / Forward).
        if window?.firstResponder === self, photoMode, !selectedPaths.isEmpty, let rot = onRotate,
            event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            if event.keyCode == 33 { rot(-1); return true }        // [
            if event.keyCode == 30 { rot(1); return true }         // ]
        }
        return super.performKeyEquivalent(with: event)
    }

    /// 0.16: number keys in Photography mode, with the modifiers chosen in Settings > Keys:
    /// stars (0-5) and Photo Mechanic colour classes (0-8). True if the key was used.
    func photoDigit(_ event: NSEvent) -> Bool {
        guard photoMode else { return false }
        let f = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let digit: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8,
                                    82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8]
        guard let n = digit[event.keyCode] else { return false }
        // 1.0.0-alpha.26 (user): nothing selected - Cmd-1/2/3 switch views, as everywhere else.
        if f == .command && (1...2).contains(n) && selectedPaths.isEmpty { return false }   // alpha.51: two views
        func matches(_ m: String) -> Bool {
            switch m {
            case "cmd": return f == .command
            case "ctrl": return f == .control
            case "opt": return f == .option
            case "shift": return f == .shift
            default: return f.isEmpty
            }
        }
        if matches(Prefs.colourModifier), let set = onColorClass {
            set(n)
            return true
        }
        let star = Prefs.starModifier
        if n <= 5, matches(star) || (star == "ctrl" && f.isEmpty), let rate = onRate {
            rate(n)
            return true
        }
        return false
    }

    /// alpha.28: the names in the folders shown (from the pane's listing in memory), for a drag.
    var onFolderNames: (() -> [String: [String]])?

    /// alpha.93: the arrows while the preview moves within a selected range (true = taken).
    var onPreviewStep: ((Int) -> Bool)?

    /// alpha.73: Rotate Left (-1) / Right (1) for the selected pictures.
    var onRotate: ((Int) -> Void)?

    /// 0.18.15: the I key opens Edit Metadata for the selected pictures.
    var onKeyI: (() -> Bool)?
    /// alpha.149: Shift-F (Elvis: reveal in a new tab).
    var onShiftF: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        cancelClickRename()
        if FastPreview.shared.handleKey(event) { return }   // PhotoLab: Z / Cmd-0 zoom the preview
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 34 && (flags.isEmpty || flags == .capsLock), onKeyI?() == true { return }
        if event.keyCode == 3 && flags.intersection([.shift, .command, .option, .control]) == .shift, onShiftF?() == true { return }
        // alpha.93 (user): previewing a selected range - the arrows go through those pictures only
        if [123, 124, 125, 126].contains(event.keyCode) && !flags.contains(.shift) && !flags.contains(.command),
            onPreviewStep?(event.keyCode == 123 || event.keyCode == 126 ? -1 : 1) == true { return }
        switch event.keyCode {
        case 49:
            if flags == .option { onOptionSpace?() } else { onSpace?() }
            return
        case 53:
            if onEscape?() == true { return }
        case 48:
            if flags.isEmpty, onTab?() == true { return }
        case 36, 76:
            if flags.isEmpty { onRename?(); return }
        case 29, 18, 19, 20, 21, 23, 22, 26, 28, 82, 83, 84, 85, 86, 87, 88, 89, 91:
            // Number keys in Photography mode: stars and colour classes, with the keys chosen in
            // Settings > Keys (0.16).
            if photoDigit(event) { return }
        case 123: move(-1, extend: flags.contains(.shift)); return
        case 124: move(1, extend: flags.contains(.shift)); return
        case 126:
            if flags.contains(.command) { onGoUp?(); return }
            if flags.contains(.option) && flags.contains(.shift) { extendToEnd(down: false); return }
            if keepsRange(flags) { scrollRows(-1); return }
            move(-columns, extend: flags.contains(.shift)); return
        case 125:
            if flags.contains(.command) {
                if let i = selection.first { onOpen?(entries[i]) }
                return
            }
            if flags.contains(.option) && flags.contains(.shift) { extendToEnd(down: true); return }
            if keepsRange(flags) { scrollRows(1); return }
            move(columns, extend: flags.contains(.shift)); return
        default:
            break
        }
        super.keyDown(with: event)
    }

    /// alpha.31 (user): with several thumbnails selected, Up / Down (no Shift) scroll the view a row
    /// and keep the selection; Shift-Up / Shift-Down still change it.
    private func keepsRange(_ flags: NSEvent.ModifierFlags) -> Bool {
        return selection.count > 1 && !flags.contains(.shift) && !flags.contains(.command)
    }

    /// Scroll by whole rows of thumbnails (negative: up), aligned to the rows, the selection unchanged.
    private func scrollRows(_ n: Int) {
        guard let sv = enclosingScrollView else { return }
        let clip = sv.contentView
        let rowH = cellHeight + pad
        let vis = clip.bounds
        let maxY = max(0, bounds.height - vis.height)
        let firstRow = Int((vis.minY / rowH).rounded())
        let y = min(maxY, max(0, CGFloat(firstRow + n) * rowH))
        if y == vis.minY { return }
        clip.setBoundsOrigin(NSPoint(x: vis.minX, y: y))
        sv.reflectScrolledClipView(clip)
        needsDisplay = true
    }

    /// alpha.122 (user, as Finder): Option-Shift-Down selects from where the selection started to the last
    /// picture (Up: to the first); Shift and the arrows then move that far end, the start staying put.
    private func extendToEnd(down: Bool) {
        if entries.isEmpty { return }
        let a: Int
        if let x = anchor, x >= 0, x < entries.count, selection.contains(x) { a = x }
        else { a = (down ? selection.first : selection.last) ?? (down ? 0 : entries.count - 1) }
        let to = down ? entries.count - 1 : 0
        anchor = a
        selection = IndexSet(integersIn: min(a, to)...max(a, to))
        cursor = to
        if Prefs.photoArrowSteps { stepScroll(to: to) } else { scrollTo(to) }
        changed()
    }

    private func move(_ d: Int, extend: Bool) {
        if entries.isEmpty { return }
        // From the moving end of the selection (where the last arrow or Shift-click went), as in Finder.
        var from: Int
        if let c = cursor, c >= 0, c < entries.count, selection.contains(c) {
            from = c
        } else {
            from = (d > 0 ? selection.last : selection.first) ?? (d > 0 ? -1 : entries.count)
        }
        let to = max(0, min(entries.count - 1, from + d))
        if extend, let a = anchor, a < entries.count {
            selection = IndexSet(integersIn: min(a, to)...max(a, to))
            cursor = to
        } else {
            selection = IndexSet(integer: to)
            anchor = to
            cursor = to
        }
        if Prefs.photoArrowSteps {
            // 0.16: whole rows, no scrolling animation: the view jumps only when the selection leaves it.
            stepScroll(to: to)
        } else {
            // One row of thumbnails ahead stays in view in the direction of travel.
            let ahead = d > 0 ? min(entries.count - 1, to + columns) : max(0, to - columns)
            scrollTo(ahead)
            scrollTo(to)
        }
        changed()
    }

    /// Show the row of picture `i` by jumping whole rows (no animation). Nothing moves while it is
    /// fully in view; otherwise the view is placed so the row is at the top (going up) or the bottom
    /// (going down), aligned to the rows.
    private func stepScroll(to i: Int) {
        guard let sv = enclosingScrollView else { scrollTo(i); return }
        let clip = sv.contentView
        let rowH = cellHeight + pad
        let row = i / columns
        let vis = clip.bounds
        let rowTop = pad + CGFloat(row) * rowH
        let rowBottom = rowTop + cellHeight
        if rowTop >= vis.minY && rowBottom <= vis.maxY { return }
        let visibleRows = max(1, Int((vis.height - pad) / rowH))
        let first = rowTop < vis.minY ? row : max(0, row - visibleRows + 1)
        let maxY = max(0, bounds.height - vis.height)
        let y = min(maxY, CGFloat(first) * rowH)
        clip.setBoundsOrigin(NSPoint(x: vis.minX, y: y))
        sv.reflectScrolledClipView(clip)
        needsDisplay = true
    }

    // Edit > Select All. NSResponder declares selectAll(_:) in the 10.13 SDK, so it is overridden.
    override func selectAll(_ sender: Any?) {
        selection = IndexSet(integersIn: 0..<entries.count)
        changed()
    }
}

extension ThumbnailGrid: NSDraggingSource {
    /// Inside PhotoLab: copy or move. To other apps (Finder, Photoshop...): copy or move, and the Dock's
    /// Trash (alpha.90) - as Settings > Lockdown allows.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if ElvisDrag.read(session.draggingPasteboard) != nil { return context == .withinApplication ? [.copy] : [] }   // alpha.141: Elvis assets stay in PhotoLab
        return context == .withinApplication ? [.copy, .move, .generic] : Lockdown.dragMask(trash: true)
    }

    /// alpha.90 (user: dragging to the Trash from the contact sheet did nothing): the Dock's Trash answers
    /// "delete" and leaves the work to the app the drag came from.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation == .delete else { return }
        let dragged = FileDrag.pathsOnPasteboard(session.draggingPasteboard)
        App.log.info("DRAG \(dragged.count) item(s) from the contact sheet to the Trash")
        if !dragged.isEmpty { onDraggedToTrash?(dragged) }
    }
}

/// Finder colour label number (1-7) -> colour for the small dot.
extension ThumbnailGrid {
    /// alpha.108 (user bug): the tile's Finder tag dots. TagCache gives indexes into ColorLabel.names
    /// (0 = Red ... 6 = Gray), the same as the list; the old code read them as Finder's colour numbers
    /// (1 = Gray ... 7 = Orange), so Red showed nothing and most colours showed as another one. Now every
    /// tag is drawn, overlapping, in the list's palette (TagDotsView), ending at the tile's top right.
    static func drawTagDots(_ colors: [Int], in r: NSRect) {
        let shown = colors.filter { $0 >= 0 && $0 < TagDotsView.palette.count }
        if shown.isEmpty { return }
        let d: CGFloat = 10, step: CGFloat = 6
        let width = d + CGFloat(shown.count - 1) * step
        let x0 = r.maxX - 7 - width
        let ring = ThemeManager.shared.background
        for (i, c) in shown.enumerated() {
            let dot = NSRect(x: x0 + CGFloat(i) * step, y: r.minY + 5, width: d, height: d)
            ring.setFill()
            NSBezierPath(ovalIn: dot).fill()
            ThemeManager.color(TagDotsView.palette[c]).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: 1, dy: 1)).fill()
        }
    }
}

/// A CGImage in an NSCache.
final class CGImageBox {
    let image: CGImage
    init(_ i: CGImage) { image = i }
}

extension NSColor {
    /// 0...1 brightness in sRGB (catalog / pattern colours: 0.5).
    var brightnessComponentSafe: CGFloat {
        guard let c = usingColorSpace(NSColorSpace.sRGB) else { return 0.5 }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
    }
}
