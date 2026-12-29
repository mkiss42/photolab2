// FastPreview.swift
// Find's own lightweight preview window (Space). Faster than Quick Look for photos:
// - RAW files show the camera's embedded JPEG (never developed), other images are decoded at
//   screen size, and the next two and previous file are prepared in the background.
// - The window never takes keyboard focus, so Space, Escape and the arrow keys keep working in the list.
// - PDFs (PDFKit), text and video/audio (AVKit) get light native viewers; anything else shows the
//   system thumbnail. Cmd-Y still opens the full macOS Quick Look.
// Read-only. Previews are kept in memory only (a few screens' worth), nothing is written to disk.

import AppKit
import Quartz
import AVKit
import AVFoundation
import ImageIO

/// A panel that never becomes key: keystrokes stay with the file list.
final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { return false }
    override var canBecomeMain: Bool { return false }

    /// alpha.122 (user): the time of the last click inside the panel (see FastPreview.copySelectedText).
    private(set) var lastClick = Date.distantPast

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown { lastClick = Date() }
        super.sendEvent(event)
    }
}



final class FastPreview: NSObject, NSWindowDelegate {
    static let shared = FastPreview()

    private var panel: PreviewPanel!
    private let content = FillView()
    private let imageView = PreviewImageView()
    /// PhotoLab: pictures are shown on the zoomable canvas (imageView only lays out the viewer area).
    private let canvas = PreviewCanvas(frame: .zero)
    /// PhotoLab P22: faces and names over the picture (F, or Faces > Faces on the Preview).
    private let faceOverlay = FaceOverlayView()
    private var facesKey = ""
    private var currentEntry: FileEntry?
    private let caption = makeLabel("")
    private let note = makeLabel("")
    /// alpha.95 (user): File Info beside the picture, as Photo Mechanic's Info panel (PhotoInfoPanel).
    private let info = PhotoInfoView(place: "preview", offersDetails: false)
    private var infoWidth: NSLayoutConstraint!
    static let infoPanelWidth: CGFloat = 250
    private var infoShownWidth: CGFloat { return InfoPresets.previewShowsInfo ? FastPreview.infoPanelWidth + 6 : 0 }
    private var pdfView: PDFView?
    private var textScroll: NSScrollView?
    private var playerView: AVPlayerView?

    private weak var owner: FileListController?
    private var currentPath: String?
    private var generation = 0 {
        didSet { elvisNote.isHidden = true }         // alpha.149: a new picture: the Elvis note goes
    }
    /// alpha.149 (user): over the picture while zoomed in Elvis - "waiting for the high res version", or (red) that the
    /// asset is archived and has no high-res preview.
    private let elvisNote = NSTextField(labelWithString: "")
    /// alpha.168 (user): several items selected in the list - all of them at once (PreviewGrid.swift).
    private let grid = PreviewGridView(frame: .zero)
    /// One picture shown from the grid (Return / double-click): Escape goes back to the grid.
    private var fromGrid = false
    /// The Contact Sheet keeps alpha.93's range (several selected: the arrows move among them, one at a time).
    var nextFromSheet = false
    private var gridAllowed = true
    var showsGrid: Bool { return isVisible && !grid.isHidden }
    private let latest = AtomicInt()
    /// Clear All Disposable Caches.
    func clearMemory() { cache.removeAllObjects() }

    private lazy var cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = FastPreview.memoryBytes
        c.countLimit = 0
        FastPreview.existing = self
        return c
    }()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()
    private var normalFrame: NSRect?
    /// The window was reshaped for a PDF page; the user's own size is kept in the saved frame.
    private var shapedForPDF = false

    private func fitWindow(toAspect aspect: CGFloat) {
        guard normalFrame == nil, let screen = panel.screen ?? NSScreen.main, let cv = panel.contentView else { return }
        let vis = screen.visibleFrame
        let chromeH = panel.frame.height - cv.bounds.height + 40    // title bar + caption + insets
        let chromeW: CGFloat = 12 + 16 + infoShownWidth              // insets + scroll bar + File Info
        var h = vis.height * 0.9
        var w = (h - chromeH) * aspect + chromeW
        if w > vis.width * 0.95 {
            w = vis.width * 0.95
            h = (w - chromeW) / aspect + chromeH
        }
        let c = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        var f = NSRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        f.origin.x = min(max(vis.minX, f.origin.x), vis.maxX - w)
        f.origin.y = min(max(vis.minY, f.origin.y), vis.maxY - h)
        shapedForPDF = true
        panel.setFrame(f, display: true, animate: false)
    }

    private func restoreWindowShape() {
        guard shapedForPDF else { return }
        shapedForPDF = false
        if normalFrame == nil, let f = savedFrame() { panel.setFrame(f, display: true, animate: false) }
    }

    static let videoExts: Set<String> = ["mov", "mp4", "m4v", "3gp"]
    static let audioExts: Set<String> = ["mp3", "m4a", "wav", "aif", "aiff", "aac", "caf"]
    static let textExts: Set<String> = ["txt", "text", "md", "csv", "tsv", "json", "xml", "log", "swift", "py", "sh", "js",
                                        "css", "html", "htm", "yml", "yaml", "ini", "cfg", "conf", "c", "h", "m", "cpp",
                                        "java", "sql", "tex", "jsx", "ts", "rb", "pl", "php", "xmp", "srt", "vtt"]

    var isVisible: Bool { return panel?.isVisible == true }

    /// alpha.122 (user): Cmd-C while text is selected in the preview (File Info beside the picture, or a
    /// text file shown) copies that text, not the file. The panel never takes the keys, so Copy reaches the
    /// list or Contact Sheet first, which asks here. Only when the last click was in the preview: after a
    /// click back in the list, Copy copies the file again. true = copied here.
    func copySelectedText() -> Bool {
        guard isVisible, let p = panel, p.lastClick > FastPreview.lastClickElsewhere,
            let tv = p.firstResponder as? NSTextView, tv.selectedRange().length > 0 else { return false }
        let all = tv.string as NSString
        let text = tv.selectedRanges.map { $0.rangeValue }
            .filter { $0.length > 0 && NSMaxRange($0) <= all.length }
            .map { all.substring(with: $0) }
            .joined(separator: "\n")
        guard !text.isEmpty else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        App.log.info("Copied \(text.count) characters of text from the preview")
        return true
    }

    /// The last click in any other PhotoLab window (BrowserWindow event monitor, AppDelegate).
    static var lastClickElsewhere = Date.distantPast

    /// Non-image files that get a picture thumbnail in the grid (from Quick Look's thumbnailer).
    static func thumbnailable(_ name: String) -> Bool {
        return ThumbTrack.otherTypes.contains(Paths.fileExtension(name).lowercased())   // alpha.77: one list (ThumbTrack)
    }

    private override init() {
        super.init()
        FastPreview.applyMemorySetting()
    }

    /// alpha.93 (user): screen-size previews kept ready in memory - a share of this Mac's RAM (Settings,
    /// 25% by default), as Photo Mechanic keeps its previews: each preview read once (from the picture's
    /// embedded JPEG where it has one) and kept decoded, so going back and forth through a shoot only
    /// shows finished pictures. macOS can still take memory back under pressure (NSCache).
    static var memoryPercent: Int {
        let d = UserDefaults.standard
        return d.object(forKey: "previewMemoryPercent") == nil ? 25 : max(5, min(60, d.integer(forKey: "previewMemoryPercent")))
    }
    static var memoryBytes: Int {
        return Int(Double(ProcessInfo.processInfo.physicalMemory) * Double(memoryPercent) / 100)
    }
    static func applyMemorySetting() {
        existing?.cache.totalCostLimit = memoryBytes
    }
    private static var existing: FastPreview?
    /// How many pictures to read ahead while arrowing: more when the memory allows (a screen-size
    /// preview is ~15 MB decoded).
    private var aheadCount: Int { return FastPreview.memoryBytes >= 2 << 30 ? 8 : 3 }
    private var behindCount: Int { return FastPreview.memoryBytes >= 2 << 30 ? 2 : 1 }

    // MARK: Open / close

    func toggle(for list: FileListController) {
        if isVisible && owner === list {
            close()
            return
        }
        guard !list.selectedPaths().isEmpty else {
            NSSound.beep()
            return
        }
        if panel == nil { build() }
        owner = list
        ext = []
        gridAllowed = !nextFromSheet
        fromGrid = false
        applyTheme()
        if !isVisible {
            if let f = savedFrame() { panel.setFrame(f, display: false) } else { defaultFrame() }
            panel.orderFront(nil)
        }
        show(force: true)
        Log.shared?.info("Fast preview opened")
    }

    // MARK: Outside a list (alpha.102, user: the Desktop's Space preview is this one, not Quick Look)

    private var ext: [FileEntry] = []
    private var extIndex = 0
    var showsExternal: Bool { return isVisible && owner == nil && !ext.isEmpty }

    /// Show `items[index]`; the arrows (stepExternal) move through `items`.
    func showExternal(_ items: [FileEntry], index: Int) {
        guard !items.isEmpty else { NSSound.beep(); return }
        if panel == nil { build() }
        owner = nil
        rangePaths = []
        ext = items
        extIndex = max(0, min(items.count - 1, index))
        applyTheme()
        if !isVisible {
            if let f = savedFrame() { panel.setFrame(f, display: false) } else { defaultFrame() }
            panel.orderFront(nil)
        }
        show(force: true)
        Log.shared?.info("Fast preview opened (Desktop, \(items.count) item(s))")
    }

    /// One step; false at an end (beeps). Returns the entry now shown.
    @discardableResult
    func stepExternal(_ d: Int) -> FileEntry? {
        guard showsExternal else { return nil }
        let to = extIndex + d
        guard to >= 0, to < ext.count else { NSSound.beep(); return nil }
        extIndex = to
        show(force: true)
        return ext[to]
    }

    /// alpha.174: a volume is about to be ejected: close what is shown from it.
    func leaveVolume(_ root: String) {
        if let p = currentPath, !Paths.isInside(p, root: root) { return }
        close()
    }

    func close() {
        guard isVisible else { return }
        ext = []
        rangePaths = []
        fromGrid = false
        hideGrid()
        stopMedia()
        if normalFrame == nil && !shapedForPDF { saveFrame() }
        if shapedForPDF, let f = savedFrame() { shapedForPDF = false; panel.setFrame(f, display: false) }
        panel.orderOut(nil)
        hideViewers()            // alpha.174: a PDF stayed open after the preview was closed (its drive could not be ejected)
        generation += 1
        latest.value = generation
        queue.cancelAllOperations()
        currentPath = nil
        info.clearInfo()
    }

    /// alpha.95: File Info in Preview (alpha.97: in the Metadata menu).
    @objc func toggleFileInfo(_ sender: Any?) {
        InfoPresets.previewShowsInfo = !InfoPresets.previewShowsInfo
        App.log.info("PREVIEW file info \(InfoPresets.previewShowsInfo ? "on" : "off")")
        guard panel != nil else { return }
        applyInfoShown()
        if isVisible && InfoPresets.previewShowsInfo, let list = owner { info.show(list.selectedRowEntries().first, settle: false) }
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleFileInfo(_:)) { item.state = InfoPresets.previewShowsInfo ? .on : .off }
        return true
    }

    private func applyInfoShown() {
        let on = InfoPresets.previewShowsInfo
        info.isHidden = !on
        infoWidth.constant = on ? FastPreview.infoPanelWidth : 0
        if !on { info.clearInfo() }
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    /// The list's selection changed.
    func selectionChanged(from list: FileListController) {
        guard isVisible, owner === list else { return }
        if list.selectedPaths().isEmpty {
            close()
            return
        }
        // alpha.93: a new selection ends the range (one picture: free movement through the sheet again;
        // several: they become the range)
        let sel = list.selectedPaths()
        if fromGrid && Set(sel) != Set(rangePaths) {      // alpha.168: a new selection - the grid (or one picture) again
            fromGrid = false
            rangePaths = []
        }
        if !rangePaths.isEmpty && Set(sel) != Set(rangePaths) {
            rangePaths = sel.count > 1 ? sel : []
            rangeIndex = 0
        }
        show(force: false)
    }

    // MARK: Range (alpha.93, user)

    /// The pictures selected when the preview opened (in the sheet's order): the arrows move only among
    /// them while they stay selected. Empty = free movement.
    private var rangePaths: [String] = []
    private var rangeIndex = 0

    func startRange(_ paths: [String]) {
        rangePaths = paths.count > 1 ? paths : []
        rangeIndex = 0
        if !rangePaths.isEmpty { show(force: true) }
    }

    /// One step through the range (true = done here; false = no range, the sheet moves as usual).
    func stepRange(_ d: Int) -> Bool {
        guard isVisible, rangePaths.count > 1 else { return false }
        let n = rangePaths.count
        let to = max(0, min(n - 1, rangeIndex + d))
        if to == rangeIndex { NSSound.beep(); return true }
        rangeIndex = to
        show(force: true)
        return true
    }

    /// The entry the preview shows: the range's current one, else the first selected.
    private func rangeEntry(_ list: FileListController, _ entries: [FileEntry]) -> FileEntry? {
        guard rangePaths.count > 1, rangeIndex < rangePaths.count else { return entries.first }
        let p = rangePaths[rangeIndex]
        return entries.first { $0.path == p } ?? list.node(forPath: p)?.entry ?? entries.first
    }

    /// Option-Space or double-click: fill the screen / back to the normal size.
    func toggleFill() {
        guard isVisible, let screen = panel.screen ?? NSScreen.main else { return }
        if let f = normalFrame {
            normalFrame = nil
            panel.setFrame(f, display: true, animate: false)
        } else {
            saveFrame()
            normalFrame = panel.frame
            panel.setFrame(screen.visibleFrame, display: true, animate: false)
        }
        if currentPath != nil { show(force: true) }
    }

    // MARK: Building

    private func build() {
        let p = PreviewPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.minSize = NSSize(width: 320, height: 240)
        p.delegate = self
        panel = p
        p.contentView = content
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.onDoubleClick = { [weak self] in self?.toggleFill() }
        caption.alignment = .center
        note.alignment = .center
        note.maximumNumberOfLines = 3
        note.lineBreakMode = .byWordWrapping
        canvas.onNeedsDetail = { [weak self] in self?.loadDetail() }
        canvas.onZoomChange = { [weak self] in self?.updateZoomCaption() }
        canvas.onPlaced = { [weak self] in self?.faceOverlay.needsDisplay = true }
        faceOverlay.picture = { [weak self] in self?.canvas.pictureFrame ?? .zero }
        for v in [imageView, canvas, faceOverlay, caption, note, info] as [NSView] {
            content.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        infoWidth = info.widthAnchor.constraint(equalToConstant: InfoPresets.previewShowsInfo ? FastPreview.infoPanelWidth : 0)
        info.isHidden = !InfoPresets.previewShowsInfo
        NSLayoutConstraint.activate([
            info.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            info.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            info.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -6),
            infoWidth,
            imageView.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            imageView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            imageView.trailingAnchor.constraint(equalTo: info.leadingAnchor, constant: -6),
            imageView.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -6),
            canvas.topAnchor.constraint(equalTo: imageView.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: imageView.bottomAnchor),
            faceOverlay.topAnchor.constraint(equalTo: canvas.topAnchor),
            faceOverlay.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            faceOverlay.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            faceOverlay.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            caption.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            caption.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            caption.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            note.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            note.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -40),
        ])
        grid.isHidden = true
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.onOpen = { [weak self] i in self?.openFromGrid(i) }
        content.addSubview(grid, positioned: .above, relativeTo: faceOverlay)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            grid.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -6),
        ])
        elvisNote.isHidden = true
        elvisNote.alignment = .center
        elvisNote.font = NSFont.boldSystemFont(ofSize: 13)
        elvisNote.drawsBackground = true
        elvisNote.backgroundColor = NSColor.black.withAlphaComponent(0.6)
        elvisNote.maximumNumberOfLines = 3
        elvisNote.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(elvisNote, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            elvisNote.topAnchor.constraint(equalTo: imageView.topAnchor, constant: 14),
            elvisNote.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            elvisNote.widthAnchor.constraint(lessThanOrEqualTo: imageView.widthAnchor, constant: -20),
        ])
        imageView.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        imageView.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .vertical)
        imageView.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        imageView.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 100), for: .vertical)
    }

    func applyTheme() {
        guard panel != nil else { return }
        let tm = ThemeManager.shared
        panel.appearance = tm.appearance
        content.fillColor = tm.background
        grid.applyTheme()
        caption.font = tm.smallFont
        caption.textColor = tm.secondaryText
        note.font = tm.font
        note.textColor = tm.secondaryText
        info.applyTheme()
    }

    private func defaultFrame() {
        guard let s = NSScreen.main?.visibleFrame else { return }
        let w = s.width * 0.6, h = s.height * 0.7
        panel.setFrame(NSRect(x: s.midX - w / 2, y: s.midY - h / 2, width: w, height: h), display: false)
    }

    private func savedFrame() -> NSRect? {
        guard let str = UserDefaults.standard.string(forKey: Prefs.Key.previewFrame) else { return nil }
        let f = NSRectFromString(str)
        if f.width < 320 || f.height < 240 { return nil }
        // Only if it is still on a connected screen.
        for s in NSScreen.screens where s.frame.intersects(f) { return f }
        return nil
    }

    private func saveFrame() {
        guard panel != nil else { return }
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: Prefs.Key.previewFrame)
    }

    func windowDidResize(_ notification: Notification) {
        if normalFrame == nil && !shapedForPDF { saveFrame() }
    }

    func windowDidMove(_ notification: Notification) {
        if normalFrame == nil && !shapedForPDF { saveFrame() }
    }

    func windowWillClose(_ notification: Notification) {
        info.clearInfo()
        stopMedia()
        hideViewers()
        generation += 1
        latest.value = generation
        queue.cancelAllOperations()
        currentPath = nil
    }

    // MARK: Showing

    private var maxPixels: Int {
        let scale = panel.backingScaleFactor
        let r = panel.contentView?.bounds ?? panel.frame
        let longSide = max(r.width, r.height) * scale
        // Round up to steps so a small resize reuses the cache; never more than 4096.
        let step: CGFloat = 512
        return Int(min(4096, max(1024, (longSide / step).rounded(.up) * step)))
    }

    private func key(_ e: FileEntry, _ px: Int) -> NSString {
        return NSString(string: "\(e.path)|\(e.size)|\(e.modified)|\(px)")
    }

    private func show(force: Bool) {
        let list = owner
        if list == nil && ext.isEmpty { return }
        let entries = list.map { $0.selectedRowEntries() } ?? [ext[extIndex]]   // a set row: its RAW (or JPEG)
        // alpha.168 (user): several items selected in the list - shown together in a grid
        if list != nil, gridAllowed, rangePaths.isEmpty {
            let items = entries.filter { !($0.kind == .directory || $0.isFolderLike) }
            if items.count > 1 { showGrid(items); return }
        }
        hideGrid()
        guard let e = list.map({ rangeEntry($0, entries) }) ?? entries.first else { return }
        if !force && e.path == currentPath { return }
        currentPath = e.path
        generation += 1
        latest.value = generation
        let gen = generation
        stopMedia()
        if InfoPresets.previewShowsInfo { info.show(e) }     // alpha.95: read once the selection has rested
        let index = rangePaths.count > 1 ? nil : list?.selectedRowIndex()
        let position = list == nil ? "\(extIndex + 1) of \(ext.count)"
            : rangePaths.count > 1 ? "\(rangeIndex + 1) of \(rangePaths.count) selected"
            : (index.map { "\($0 + 1) of \(list!.table.numberOfRows)" } ?? "")
        let extra = entries.count > 1 && rangePaths.count < 2 ? "  \u{00B7}  \(entries.count) selected" : ""
        panel.title = e.name
        let sizeText = e.size >= 0 ? Listing.sizeText(e.size) : ""
        let ext = e.ext.lowercased()

        // 1.0.0-alpha.22 Archives: only the thumbnail stored in the index can be shown (the file itself
        // may be on a drive that is not connected), so every kind goes the picture way.
        let archived = VirtualPlaces.isVirtual(e.path)
        if ext != "pdf" || archived { restoreWindowShape() }
        if e.kind == .directory || e.isFolderLike {
            showInfoCard(e, gen: gen)
            caption.stringValue = [e.name, position].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  ") + extra
            return
        }
        if ext == "pdf" && !archived {
            showPDF(e.path)
            caption.stringValue = [e.name, sizeText, "PDF", position].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  ") + extra
            return
        }
        if FastPreview.textExts.contains(ext) && !archived {
            showText(e.path)
            caption.stringValue = [e.name, sizeText, position].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  ") + extra
            return
        }
        if (FastPreview.videoExts.contains(ext) || FastPreview.audioExts.contains(ext)) && !archived {
            showMedia(e.path)
            caption.stringValue = [e.name, sizeText, position].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  ") + extra
            return
        }

        // Pictures (and any other file: system thumbnail).
        let px = maxPixels
        let k = key(e, px)
        currentEntry = e
        detailLoaded = nil
        canvas.newPicture()
        faceOverlay.faces = []
        facesKey = ""
        captionBase = ""
        let finalKey = "\(e.path)|\(e.size)|\(e.modified)"
        if let fs = finalSizes[finalKey] { canvas.setFinalSize(fs) }
        if let full = cache.object(forKey: key(e, FastPreview.fullPixels)) {
            showImage(full, note: nil, isFull: true)
            captionBase = captionText(e, sizeText, cachedSource[key(e, FastPreview.fullPixels) as String] ?? "", position) + extra
            caption.stringValue = captionBase
            updateZoomCaption()
        } else if let img = cache.object(forKey: k) {
            showImage(img, note: nil)
            captionBase = captionText(e, sizeText, cachedSource[k as String] ?? "", position) + extra
            caption.stringValue = captionBase
            updateZoomCaption()
        } else {
            // PhotoLab: the thumbnail at once (stretched to the final frame), the preview after the
            // selection has rested (Settings: preview delay) - key repeat through a shoot queues nothing.
            if let t = ThumbnailGrid.cachedThumbnail(for: e.path) {
                showImage(t, note: nil, isFull: false)
            } else {
                showImage(nil, note: "Loading\u{2026}")
            }
            caption.stringValue = captionText(e, sizeText, "", position) + extra
            let delay = force ? 0 : FastPreview.previewDelayMs
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in
                guard let s = self, s.generation == gen else { return }
                s.startLoad(e, px: px, gen: gen, sizeText: sizeText, position: position, extra: extra, finalKey: finalKey)
                if let l = list { s.prefetch(l, around: index, px: px, gen: gen) }
            }
            return
        }
        if let l = list { prefetch(l, around: index, px: px, gen: gen) }
    }

    /// Settings > Preview delay (ms, default 150; 0 = none).
    static var previewDelayMs: Int {
        let d = UserDefaults.standard
        return d.object(forKey: "previewDelayMs") == nil ? 150 : max(0, min(2000, d.integer(forKey: "previewDelayMs")))
    }

    private var finalSizes: [String: CGSize] = [:]

    private func startLoad(_ e: FileEntry, px: Int, gen: Int, sizeText: String, position: String, extra: String, finalKey: String) {
        // The final pixel size from the header (shared reader: nearly free), so Z goes there at once.
        if finalSizes[finalKey] == nil && PhotoFormats.isImage(e.name) {
            let path = e.path, size = e.size, mod = e.modified
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let fs = ImageMeta.finalSize(path, size: size, modified: mod)
                DispatchQueue.main.async {
                    guard let s = self, let fs = fs else { return }
                    s.finalSizes[finalKey] = fs
                    if s.finalSizes.count > 2000 { s.finalSizes.removeAll() }
                    if s.generation == gen { s.canvas.setFinalSize(fs) }
                }
            }
        }
        do {
            load(e, px: px, gen: gen, priority: .veryHigh, interim: { [weak self] img in
                guard let s = self, s.generation == gen else { return }
                s.showImage(img, note: nil, isFull: false)
                s.caption.stringValue = s.captionText(e, sizeText, "quick thumbnail \u{00B7} reading the full picture\u{2026}", position) + extra
            }) { [weak self] img, source in
                guard let s = self, s.generation == gen else { return }
                if let img = img {
                    s.showImage(img, note: nil)
                    s.captionBase = s.captionText(e, sizeText, source, position) + extra
                    s.caption.stringValue = s.captionBase
                    s.updateZoomCaption()
                } else {
                    // No picture for this kind of file: a quick glance at its details instead.
                    s.showInfoCard(e, gen: gen)
                    s.caption.stringValue = s.captionText(e, "", "Cmd-Y for Quick Look", position) + extra
                }
            }
        }
    }

    private var cachedSource: [String: String] = [:]

    private func captionText(_ e: FileEntry, _ size: String, _ source: String, _ pos: String) -> String {
        return [e.name, factsText(e.path), size, source, pos].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  ")
    }

    /// PhotoLab: stars and colour class in the caption (photography mode knows them).
    private func factsText(_ path: String) -> String {
        guard let f = owner?.factsProvider?(path) else { return "" }
        var parts: [String] = []
        if let r = f.rating, r != 0 { parts.append(r < 0 ? "Rejected" : String(repeating: "\u{2605}", count: min(5, r))) }
        if let cc = f.shownColorClass, cc >= 1, cc <= 8 { parts.append("\u{25A0} " + Prefs.colorClassNames[cc - 1]) }
        return parts.joined(separator: " ")
    }

    /// Stars / colour changed while the preview is open.
    func refreshCaption() {
        guard isVisible, let e = currentEntry, !captionBase.isEmpty else { return }
        let old = captionBase
        let parts = old.components(separatedBy: "  \u{00B7}  ")
        guard let name = parts.first, name == e.name else { return }
        var rest = Array(parts.dropFirst())
        // Drop the old facts part (stars / colour) if it was there.
        if let f = rest.first, f.hasPrefix("\u{2605}") || f.hasPrefix("\u{25A0}") || f.hasPrefix("Rejected") { rest.removeFirst() }
        let ft = factsText(e.path)
        captionBase = ([name] + (ft.isEmpty ? [] : [ft]) + rest).joined(separator: "  \u{00B7}  ")
        caption.stringValue = captionBase
        updateZoomCaption()
    }

    private func load(_ e: FileEntry, px: Int, gen: Int, priority: Operation.QueuePriority,
                      interim: ((NSImage) -> Void)? = nil, done: ((NSImage?, String) -> Void)?) {
        let k = key(e, px)
        let flag = latest
        let slowKind = PreviewCache.worthCaching(name: e.name, size: e.size)
        let op = BlockOperation(block: {})
        op.queuePriority = priority
        op.addExecutionBlock { [weak self, weak op] in
            // gen < 0: a read ahead (PhotoLab): kept while its picture is still among the next ones.
            if op?.isCancelled == true || (gen >= 0 && flag.value != gen) { return }
            if gen < 0 && !FastPreview.aheadWanted(k as String) { return }
            var r: (image: CGImage, source: String)? = nil
            if slowKind, let q = ImageMeta.preview(path: e.path, maxPixels: px, allowSlow: false) {
                if q.source == "saved preview" {
                    r = q
                } else {
                    // Photoshop's own small thumbnail at once; the full picture follows.
                    let img = NSImage(cgImage: q.image, size: NSSize(width: q.image.width, height: q.image.height))
                    DispatchQueue.main.async { if flag.value == gen { interim?(img) } }
                }
            }
            if r == nil {
                if op?.isCancelled == true || (gen >= 0 && flag.value != gen) { return }
                r = ImageMeta.preview(path: e.path, maxPixels: px)
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                var ns: NSImage? = nil
                if let r = r {
                    let img = NSImage(cgImage: r.image, size: NSSize(width: r.image.width, height: r.image.height))
                    s.cache.setObject(img, forKey: k, cost: r.image.width * r.image.height * 4)
                    s.cachedSource[k as String] = r.source
                    if s.cachedSource.count > 5000 { s.cachedSource.removeAll() }
                    ns = img
                }
                done?(ns, r?.source ?? "")
            }
        }
        queue.addOperation(op)
    }

    /// Prepare the next two and the previous picture so arrowing through a shoot is instant.
    // PhotoLab (as PhotoLab 1/2): read ahead in the direction you are going - the next 3 pictures and
    // the one behind - and keep those reads going while you arrow (they are not dropped when you move
    // on; only pictures that left the window are skipped).
    private static let aheadLock = NSLock()
    private static var ahead = Set<String>()
    fileprivate static func aheadWanted(_ k: String) -> Bool {
        aheadLock.lock(); defer { aheadLock.unlock() }
        return ahead.contains(k)
    }
    private var lastIndex: Int?

    private func prefetch(_ list: FileListController, around index: Int?, px: Int, gen: Int) {
        guard let i = index else { return }
        let back = lastIndex.map { i < $0 } ?? false
        lastIndex = i
        var want: [(FileEntry, NSString)] = []
        // The next pictures in that direction (sidecars and other files skipped), then one behind.
        func collect(_ dir: Int, _ count: Int) {
            var j = i + dir, got = 0, tries = 0
            while got < count && tries < 40, let n = list.table.item(atRow: j) as? FileNode {
                let e = n.entry
                tries += 1
                j += dir
                guard e.kind == .file, PhotoFormats.isImage(e.name), !PhotoFormats.isSidecar(e.name) else { continue }
                got += 1
                // Never read big Photoshop files ahead: only what you actually look at.
                if PreviewCache.worthCaching(name: e.name, size: e.size) { continue }
                want.append((e, key(e, px)))
            }
        }
        collect(back ? -1 : 1, aheadCount)
        collect(back ? 1 : -1, behindCount)
        FastPreview.aheadLock.lock()
        FastPreview.ahead = Set(want.map { $0.1 as String })
        FastPreview.aheadLock.unlock()
        for (e, k) in want where cache.object(forKey: k) == nil && !queuedAhead.contains(k as String) {
            queuedAhead.insert(k as String)
            load(e, px: px, gen: -1, priority: .low) { [weak self] _, _ in self?.queuedAhead.remove(k as String) }
        }
    }
    private var queuedAhead = Set<String>()

    // MARK: Viewers

    // MARK: Glance card (folders, apps, documents without a picture preview)

    private var infoCard: NSView?

    private func showInfoCard(_ e: FileEntry, gen: Int) {
        hideViewers()
        let tm = ThemeManager.shared
        let icon = NSImageView()
        let img = IconCache.shared.largeIcon(for: e)
        img.size = NSSize(width: 128, height: 128)
        icon.image = img
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 128).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 128).isActive = true
        let name = NSTextField(wrappingLabelWithString: e.name)
        name.font = NSFont.systemFont(ofSize: tm.font.pointSize + 3)
        name.textColor = tm.text
        name.preferredMaxLayoutWidth = 360
        func row(_ k: String, _ v: String) -> NSTextField {
            let f = NSTextField(labelWithString: "")
            f.attributedStringValue = {
                let a = NSMutableAttributedString(string: k + "  ", attributes: [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.secondaryText])
                a.append(NSAttributedString(string: v, attributes: [AttrKey.font: tm.font, AttrKey.foregroundColor: tm.text]))
                return a
            }()
            f.lineBreakMode = .byTruncatingMiddle
            return f
        }
        let kind = KindCache.shared.kind(e)
        let sizeRow = row("Size", e.isFolderLike ? "Calculating\u{2026}" : "\(Listing.sizeText(e.size)) (\(e.size) bytes)")
        let rows: [NSView] = [name, row("Kind", kind), sizeRow,
                              row("Created", InspectorController.dateText(e.created)),
                              row("Modified", InspectorController.dateText(e.modified)),
                              row("Where", Paths.parent(e.path))]
        let text = NSStackView(views: rows)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 6
        let card = NSStackView(views: [icon, text])
        card.orientation = .horizontal
        card.alignment = .centerY
        card.spacing = 20
        let holder = FillView()
        holder.addSubview(card)
        card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor, constant: -40),
        ])
        infoCard = holder
        place(holder)
        if e.isFolderLike {
            let flag = latest
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak sizeRow] in
                let r = FolderSize.compute(e.path, isCancelled: { flag.value != gen })
                DispatchQueue.main.async {
                    guard let s = self, s.generation == gen, !r.cancelled, let f = sizeRow else { return }
                    var t = "\(Listing.sizeText(r.bytes)) \u{00B7} \(r.files) file\(r.files == 1 ? "" : "s")"
                    if r.folders > 0 { t += " in \(r.folders) folder\(r.folders == 1 ? "" : "s")" }
                    let a = NSMutableAttributedString(string: "Size  ", attributes: [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.secondaryText])
                    a.append(NSAttributedString(string: t, attributes: [AttrKey.font: tm.font, AttrKey.foregroundColor: tm.text]))
                    f.attributedStringValue = a
                }
            }
        }
    }

    private func hideViewers() {
        infoCard?.removeFromSuperview()
        infoCard = nil
        pdfView?.removeFromSuperview()
        pdfView = nil
        textScroll?.removeFromSuperview()
        textScroll = nil
        playerView?.removeFromSuperview()
        playerView = nil
        imageView.isHidden = true
        canvas.isHidden = false
    }

    private func showImage(_ img: NSImage?, note text: String?, isFull: Bool = false) {
        hideViewers()
        imageView.image = nil
        if let i = img, let cg = i.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            canvas.setImage(cg, isFull: isFull)
            facesFor(cg, isFull: isFull)
        } else if img == nil {
            canvas.clear()      // alpha.71: "Loading..." on an empty window, never over the previous picture
            faceOverlay.faces = []
        }
        note.stringValue = text ?? ""
        note.isHidden = text == nil
    }

    // MARK: PhotoLab P22: faces on the preview

    func toggleFaces() {
        PreviewFaces.on = !PreviewFaces.on
        faceOverlay.faces = []
        facesKey = ""
        if PreviewFaces.on, let img = canvas.currentImage { facesFor(img, isFull: true) }
        App.log.info("PREVIEW faces \(PreviewFaces.on ? "on" : "off")")
    }

    /// The faces of the picture on screen - from the version the preview already holds (no reads).
    /// A small first version (an embedded thumbnail) waits for the bigger one.
    private func facesFor(_ cg: CGImage, isFull: Bool) {
        guard PreviewFaces.on, let e = currentEntry, max(cg.width, cg.height) >= 700 || isFull else { return }
        let key = "\(e.path)|\(e.size)|\(e.modified)"
        if facesKey == key { return }
        facesKey = key
        PreviewFaces.shared.analyse(cg, key: key) { [weak self] faces in
            guard let s = self, s.facesKey == key else { return }
            s.faceOverlay.faces = faces
        }
    }

    // MARK: PhotoLab zoom (Z, double-click, Cmd +/-/0 while the preview shows a picture)

    var showsPicture: Bool { return isVisible && !canvas.isHidden && canvas.hasPicture }

    // MARK: alpha.168 (user): the grid of several selected items

    private func showGrid(_ items: [FileEntry]) {
        stopMedia()
        hideViewers()
        generation += 1
        latest.value = generation
        queue.cancelAllOperations()
        currentPath = nil
        currentEntry = nil
        canvas.isHidden = true
        faceOverlay.isHidden = true
        note.isHidden = true
        elvisNote.isHidden = true
        info.isHidden = true                    // File Info leaves the room to the pictures (the setting stays)
        infoWidth.constant = 0
        restoreWindowShape()
        let wasHidden = grid.isHidden
        grid.isHidden = false
        grid.applyTheme()
        grid.show(items)
        if wasHidden { Log.shared?.info("Fast preview grid: \(items.count) item(s)") }
        panel.title = "\(items.count) selected"
        caption.stringValue = "\(items.count) selected  \u{00B7}  arrows move  \u{00B7}  Return or double-click shows one on its own"
    }

    private func hideGrid() {
        guard panel != nil, !grid.isHidden else { return }
        grid.isHidden = true
        grid.stop()
        canvas.isHidden = false
        faceOverlay.isHidden = false
        applyInfoShown()
    }

    /// One of the grid's items on its own; the arrows move through the grid's items, Escape goes back.
    private func openFromGrid(_ i: Int) {
        let paths = grid.entries.map { $0.path }
        guard i >= 0, i < paths.count else { return }
        fromGrid = true
        rangePaths = paths
        rangeIndex = i
        show(force: true)
    }

    private func backToGrid() {
        let i = rangeIndex
        fromGrid = false
        rangePaths = []
        show(force: true)
        grid.setHighlight(i)
    }

    /// From the list / contact sheet's keyDown (the panel never takes the keys). true = handled.
    func handleKey(_ event: NSEvent) -> Bool {
        let gflags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if showsGrid && gflags.isEmpty {
            switch event.keyCode {
            case 123: grid.step(dx: -1, dy: 0); return true
            case 124: grid.step(dx: 1, dy: 0); return true
            case 125: grid.step(dx: 0, dy: 1); return true
            case 126: grid.step(dx: 0, dy: -1); return true
            case 36, 76: openFromGrid(grid.highlighted); return true
            default: return false
            }
        }
        if isVisible && fromGrid && gflags.isEmpty {
            switch event.keyCode {
            case 53: backToGrid(); return true
            case 123, 126: _ = stepRange(-1); return true
            case 124, 125: _ = stepRange(1); return true
            default: break
            }
        }
        guard showsPicture else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.isEmpty && ch == "z" {
            canvas.toggleZoom()
            // alpha.150 (user): "1:1" of the 1600 preview needs nothing bigger to the canvas - in Elvis, Z asks anyway
            if canvas.intent != .fit, let e = currentEntry, ElvisCatalog.isElvis(e.path) { loadDetail() }
            return true
        }
        if flags.isEmpty && ch == "f" { toggleFaces(); return true }
        if flags == .command && ch == "0" { canvas.fit(); return true }
        if flags.isEmpty && ch == "d", let e = currentEntry, PhotoFormats.isRaw(e.name) { decodeFullRAW(e); return true }
        return false
    }

    /// PhotoLab (Decode Full Image): D develops the RAW itself at full size (slow: reads the whole file).
    /// Without it the preview shows the camera's largest embedded JPEG, which some cameras keep small.
    private func decodeFullRAW(_ e: FileEntry) {
        let gen = generation
        let base = captionBase
        caption.stringValue = base + "  \u{00B7}  developing the RAW at full size\u{2026}"
        App.log.info("Decode full RAW requested (reads the whole file)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let url = NSURL(fileURLWithPath: e.path)
            var img: CGImage? = nil
            if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
                let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                          kCGImageSourceThumbnailMaxPixelSize: FastPreview.fullPixels, kCGImageSourceShouldCacheImmediately: true]
                img = CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary)
                IOLog.smallRead(e.path, bytes: e.size)
            }
            DispatchQueue.main.async {
                guard let s = self, s.generation == gen else { return }
                guard let cg = img else { s.caption.stringValue = base + "  \u{00B7}  macOS could not develop this RAW"; return }
                s.detailLoaded = e.path
                s.canvas.setFinalSize(CGSize(width: cg.width, height: cg.height))
                s.canvas.setImage(cg, isFull: true)
                s.facesFor(cg, isFull: true)
                s.captionBase = base + "  \u{00B7}  RAW developed by macOS \(cg.width)\u{00D7}\(cg.height)"
                s.caption.stringValue = s.captionBase
                s.updateZoomCaption()
            }
        }
    }

    /// Cmd = / Cmd - (the menu's thumbnail size keys): zoom the preview instead while it shows a picture.
    func stepZoom(up: Bool) -> Bool {
        guard showsPicture else { return false }
        canvas.stepZoom(up: up)
        return true
    }

    private var captionBase = ""
    private func updateZoomCaption() {
        guard !captionBase.isEmpty else { return }
        caption.stringValue = captionBase + "  \u{00B7}  " + canvas.zoomLabel
    }

    /// Zoomed past what is on screen: the biggest version there is (RAW: the largest embedded preview).
    private var detailLoaded: String?
    private func loadDetail() {
        // Only when zoomed in: in Fit the screen-size version (on its way) is enough.
        if canvas.intent != .fit, let e = currentEntry, detailLoaded != e.path, ElvisCatalog.isElvis(e.path) { loadElvisDetail(e); return }
        guard canvas.intent != .fit, let e = currentEntry, detailLoaded != e.path, e.kind == .file, PhotoFormats.isImage(e.name) else { return }
        detailLoaded = e.path
        let gen = generation
        load(e, px: FastPreview.fullPixels, gen: gen, priority: .veryHigh) { [weak self] img, _ in
            guard let s = self, s.generation == gen, let img = img else { return }
            s.showImage(img, note: nil, isFull: true)
            if PhotoFormats.isRaw(e.name), !s.captionBase.contains("press D") {
                s.captionBase += "  \u{00B7}  embedded \(Int(img.size.width))\u{00D7}\(Int(img.size.height)), press D for the full RAW"
                s.caption.stringValue = s.captionBase
                s.updateZoomCaption()
            }
        }
    }
    static let fullPixels = 16384

    private func showElvisNote(_ text: String, archived: Bool) {
        elvisNote.stringValue = "  " + text + "  "
        elvisNote.textColor = archived ? NSColor(calibratedRed: 0.98, green: 0.27, blue: 0.24, alpha: 1) : .white
        elvisNote.isHidden = false
    }

    /// alpha.149 (user): Z on an Elvis picture - blown up at once to the picture's real size (from its record),
    /// then Elvis's preview of that size, which Elvis makes on demand (it takes a while), swapped in when it comes.
    /// An archived asset: nothing is asked for (Elvis would fetch it from tape, past the restore queue) - the
    /// picture is still blown up, and a red note says so. The client asks Elvis about the asset fresh first, too.
    private func loadElvisDetail(_ e: FileEntry) {
        detailLoaded = e.path
        let gen = generation
        let cat = ElvisCatalog.shared
        guard let r = cat.ref(e.path), r.kind == .asset else { return }
        let ext = Paths.fileExtension(e.name).lowercased()
        let wanted = PhotoFormats.isImage(e.name) && ext != "dng"        // as the Elvis Browser (no DNGs, no documents)
        let archivedMsg = "High res preview not available.\nThis asset is archived."
        if r.archived { showElvisNote(archivedMsg, archived: true) } else if wanted { showElvisNote("Waiting for Elvis to make the high res version\u{2026}", archived: false) }
        Elvis.queue.async { [weak self] in
            let md = cat.cachedRecord(e.path) ?? cat.record(e.path).metadata ?? [:]
            let w = ElvisClient.int(md["width"]) ?? 0, h = ElvisClient.int(md["height"]) ?? 0
            DispatchQueue.main.async {
                // alpha.150 (user): not DNGs - their stored dimensions are wrong (and their preview is already their biggest)
                guard let s = self, s.generation == gen, w > 0, h > 0, ext != "dng" else { return }
                s.canvas.setFinalSize(CGSize(width: w, height: h))      // blown up now
            }
            guard wanted, !r.archived, let c = cat.client else { return }
            var img: CGImage? = nil
            var why: ElvisError? = nil
            do {
                let data = try c.bigPreview(id: r.id, archivedField: cat.archivedField, px: max(w, h) > 0 ? max(w, h) : 7680)
                if let src = CGImageSourceCreateWithData(data as CFData, nil) { img = CGImageSourceCreateImageAtIndex(src, 0, nil) }
            } catch let x as ElvisError { why = x } catch {}
            DispatchQueue.main.async {
                guard let s = self, s.generation == gen else { return }
                if let cg = img {
                    s.canvas.setImage(cg, isFull: true)
                    s.elvisNote.isHidden = true
                    s.captionBase += "  \u{00B7}  Elvis preview \(cg.width)\u{00D7}\(cg.height)"
                    s.caption.stringValue = s.captionBase
                    s.updateZoomCaption()
                } else if let x = why, x.code == 423 {
                    s.showElvisNote(archivedMsg, archived: true)
                } else {
                    s.showElvisNote("High res preview not available: " + (why?.message ?? "Elvis sent no picture."), archived: false)
                }
            }
        }
    }

    private func place(_ v: NSView) {
        imageView.isHidden = true
        imageView.image = nil
        canvas.isHidden = true
        canvas.clear()
        note.isHidden = true
        content.addSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: imageView.topAnchor),
            v.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
            v.bottomAnchor.constraint(equalTo: imageView.bottomAnchor),
        ])
    }

    private func showPDF(_ path: String) {
        hideViewers()
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else {
            showImage(nil, note: "This PDF could not be opened")
            return
        }
        let v = PDFView()
        v.displayMode = .singlePageContinuous
        v.autoScales = true
        v.backgroundColor = ThemeManager.shared.background
        v.document = doc
        pdfView = v
        place(v)
        // Shape the window like the first page (portrait, landscape, or any other size).
        if let page = doc.page(at: 0) {
            let b = page.bounds(for: .mediaBox)
            let turned = page.rotation % 180 != 0
            let w = turned ? b.height : b.width, h = turned ? b.width : b.height
            if w > 0 && h > 0 { fitWindow(toAspect: w / h) }
        }
        // The PDF view's own scroll bar ignores the theme: use Find's.
        if let sv = v.documentView?.enclosingScrollView {
            sv.verticalScroller = ThemedScroller()
            sv.hasVerticalScroller = true
            sv.drawsBackground = false
        }
        // Start at the first page, once the window has its final shape (and again just after,
        // as PDFKit settles its layout).
        panel.contentView?.layoutSubtreeIfNeeded()
        FastPreview.showTop(v)
        for delay in [0.05, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak v] in
                if let v = v { FastPreview.showTop(v) }
            }
        }
    }

    private func showText(_ path: String) {
        hideViewers()
        let tm = ThemeManager.shared
        var text = ""
        if let fh = FileHandle(forReadingAtPath: path) {
            let d = fh.readData(ofLength: 512 * 1024)
            fh.closeFile()
            IOLog.smallRead(path, bytes: Int64(d.count))
            text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
        }
        let scroll = NSScrollView()
        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainerInset = NSSize(width: 8, height: 8)
        let font = NSFont.userFixedPitchFont(ofSize: tm.smallFont.pointSize) ?? tm.smallFont
        tv.textStorage?.setAttributedString(attributed(text, font: font, color: tm.text))
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.verticalScroller = ThemedScroller()
        textScroll = scroll
        place(scroll)
    }

    private func showMedia(_ path: String) {
        hideViewers()
        let v = AVPlayerView()
        v.controlsStyle = .inline
        let player = AVPlayer(url: URL(fileURLWithPath: path))
        v.player = player
        playerView = v
        place(v)
        player.play()
    }

    /// First page, scrolled to its top.
    static func showTop(_ v: PDFView) {
        v.goToFirstPage(nil)
        guard let doc = v.documentView, let sv = doc.enclosingScrollView else { return }
        let clip = sv.contentView
        let y = doc.isFlipped ? 0 : max(0, doc.bounds.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        sv.reflectScrolledClipView(clip)
    }

    private func stopMedia() {
        playerView?.player?.pause()
        playerView?.player = nil
    }
}

/// Image view that reports double-clicks (fill the screen) and ignores drags.
final class PreviewImageView: NSImageView {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() }
    }
}


/// Search inside PDFs (Settings-free: used when "Text in PDFs and documents" is ticked in the search
/// options). Read-only; first 300 pages, stops after about 8 million characters. Locked PDFs are skipped.
enum PDFTextReader {
    static func text(_ path: String) -> String? {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)), !doc.isLocked else { return nil }
        var out = ""
        let n = min(doc.pageCount, 300)
        var i = 0
        while i < n {
            if let p = doc.page(at: i), let s = p.string { out += s + "\n" }
            if out.count > 8_000_000 { break }
            i += 1
        }
        return out
    }
}
