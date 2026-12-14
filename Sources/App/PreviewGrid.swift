// PreviewGrid.swift
// alpha.168 (user): Space on several items selected in the list shows them together in the preview window:
// 2 side by side, 3-4 as 2 x 2, 5-6 as 3 x 2, each as big as the window allows, the file name under each.
// More than 6: the tiles keep the 6-up size and the grid scrolls to the rest. Arrows move a highlight,
// Return (or a double-click) shows one on its own (Escape: back to the grid).
// Read-only: pictures come from ImageMeta.preview at tile size (the camera's embedded JPEG for RAWs), kept in
// memory only.

import AppKit

final class PreviewGridView: NSView {
    private let scroll = NSScrollView()
    private let doc = GridDocView()
    private var tiles: [PreviewGridTile] = []
    private(set) var entries: [FileEntry] = []
    private(set) var highlighted = 0
    private var generation = 0
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 400 << 20
        return c
    }()
    /// Double-click on a tile (its index).
    var onOpen: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = doc
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Columns and rows on screen for n items (rows beyond these scroll).
    static func shape(_ n: Int) -> (cols: Int, rows: Int) {
        switch n {
        case ...1: return (1, 1)
        case 2: return (2, 1)
        case 3, 4: return (2, 2)
        default: return (3, 2)
        }
    }

    var columns: Int { return PreviewGridView.shape(entries.count).cols }

    func show(_ items: [FileEntry]) {
        let same = items.map { $0.path } == entries.map { $0.path }
        if same && !tiles.isEmpty { needsLayout = true; return }
        stop()
        entries = items
        highlighted = 0
        for t in tiles { t.removeFromSuperview() }
        tiles = items.enumerated().map { pair in
            let t = PreviewGridTile(entry: pair.element)
            t.onDoubleClick = { [weak self] in self?.onOpen?(pair.offset) }
            t.onClick = { [weak self] in self?.setHighlight(pair.offset) }
            return t
        }
        for t in tiles { doc.addSubview(t) }
        applyTheme()
        setHighlight(0)
        layoutTiles()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        loadVisible()
    }

    func stop() {
        generation += 1
        queue.cancelAllOperations()
    }

    func applyTheme() {
        for t in tiles { t.applyTheme() }
    }

    func setHighlight(_ i: Int) {
        guard !tiles.isEmpty else { return }
        highlighted = max(0, min(tiles.count - 1, i))
        for (j, t) in tiles.enumerated() { t.isHighlighted = j == highlighted }
        doc.scrollToVisible(tiles[highlighted].frame.insetBy(dx: 0, dy: -4))
    }

    /// Arrow keys: true = moved (false at an edge, beeps).
    @discardableResult
    func step(dx: Int, dy: Int) -> Bool {
        let to = highlighted + dx + dy * columns
        guard to >= 0, to < tiles.count else { NSSound.beep(); return false }
        setHighlight(to)
        loadVisible()
        return true
    }

    override func layout() {
        super.layout()
        layoutTiles()
        loadVisible()
    }

    private var lastTileSize = CGSize.zero

    private func layoutTiles() {
        guard !tiles.isEmpty else { return }
        let (cols, rows) = PreviewGridView.shape(tiles.count)
        let pad: CGFloat = 8
        let visible = scroll.contentView.bounds.size
        let scrolls = tiles.count > cols * rows
        let width = visible.width - (scrolls ? 16 : 0)
        let w = floor((width - pad * CGFloat(cols + 1)) / CGFloat(cols))
        let h = floor((visible.height - pad * CGFloat(rows + 1)) / CGFloat(rows))
        guard w > 20, h > 30 else { return }
        let totalRows = (tiles.count + cols - 1) / cols
        let docH = max(visible.height, CGFloat(totalRows) * (h + pad) + pad)
        doc.frame = NSRect(x: 0, y: 0, width: width, height: docH)
        for (i, t) in tiles.enumerated() {
            let r = i / cols, c = i % cols
            // the last row of an odd count is centred (3 items: two on top, one centred below)
            let inRow = min(cols, tiles.count - r * cols)
            let offset = CGFloat(cols - inRow) * (w + pad) / 2
            t.frame = NSRect(x: pad + offset + CGFloat(c) * (w + pad), y: pad + CGFloat(r) * (h + pad), width: w, height: h)
        }
        if lastTileSize != CGSize(width: w, height: h) {
            lastTileSize = CGSize(width: w, height: h)
            for t in tiles { t.wantsPixels = tilePixels }
        }
    }

    /// Pixels a tile's picture needs (stepped so a small resize reuses what was read).
    private var tilePixels: Int {
        let scale = window?.backingScaleFactor ?? 2
        let long = max(lastTileSize.width, lastTileSize.height) * scale
        return Int(min(2048, max(256, (long / 256).rounded(.up) * 256)))
    }

    private func loadVisible() {
        let visible = scroll.contentView.bounds.insetBy(dx: 0, dy: -lastTileSize.height)    // one row ahead
        let px = tilePixels
        let gen = generation
        for t in tiles where t.frame.intersects(visible) {
            let e = t.entry
            let k = NSString(string: "\(e.path)|\(e.size)|\(e.modified)|\(px)")
            if t.loadedKey == k as String { continue }
            if let img = cache.object(forKey: k) { t.setPicture(img, key: k as String); continue }
            if t.picture == nil, let thumb = ThumbnailGrid.cachedThumbnail(for: e.path) { t.setPicture(thumb, key: "") }
            guard !t.loading else { continue }
            t.loading = true
            let cacheRef = cache
            queue.addOperation { [weak self, weak t] in
                guard let s = self, s.generation == gen else { return }
                var img: NSImage? = nil
                if e.kind == .file, let r = ImageMeta.preview(path: e.path, maxPixels: px) {
                    img = NSImage(cgImage: r.image, size: NSSize(width: r.image.width, height: r.image.height))
                    cacheRef.setObject(img!, forKey: k, cost: r.image.width * r.image.height * 4)
                }
                DispatchQueue.main.async {
                    guard let t = t else { return }
                    t.loading = false
                    guard let s = self, s.generation == gen else { return }
                    if let i = img { t.setPicture(i, key: k as String) }
                    else if t.picture == nil { t.setPicture(IconCache.shared.largeIcon(for: e), key: k as String, isIcon: true) }
                }
            }
        }
    }

    private final class GridDocView: NSView {
        override var isFlipped: Bool { return true }
    }
}

final class PreviewGridTile: NSView {
    let entry: FileEntry
    private let imageLayer = CALayer()
    private let label = NSTextField(labelWithString: "")
    private(set) var picture: NSImage?
    var loadedKey = ""
    var loading = false
    var wantsPixels = 0
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var isHighlighted = false { didSet { applyTheme() } }

    init(entry: FileEntry) {
        self.entry = entry
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)
        label.stringValue = entry.name
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.toolTip = entry.name
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setPicture(_ img: NSImage, key: String, isIcon: Bool = false) {
        picture = img
        loadedKey = key
        imageLayer.contents = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        imageLayer.contentsGravity = isIcon ? .center : .resizeAspect
        needsLayout = true
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        label.font = tm.smallFont
        label.textColor = isHighlighted ? tm.text : tm.secondaryText
        layer?.backgroundColor = isHighlighted ? tm.selection.withAlphaComponent(0.35).cgColor : NSColor.clear.cgColor
        layer?.borderWidth = isHighlighted ? 2 : 0
        layer?.borderColor = tm.accent.cgColor
    }

    override func layout() {
        super.layout()
        let labelH: CGFloat = 18
        label.frame = NSRect(x: 4, y: 2, width: bounds.width - 8, height: labelH)        // the name under the picture
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = NSRect(x: 6, y: labelH + 4, width: bounds.width - 12, height: max(10, bounds.height - labelH - 10))
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
        if event.clickCount == 2 { onDoubleClick?() }
    }
}
