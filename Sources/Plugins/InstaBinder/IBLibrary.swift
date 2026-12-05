// IBLibrary.swift - InstaBinder release 5: custom layouts (docs/INSTABINDER.md section 9).
// The library is a folder of this Mac (~/Library/Application Support/PhotoLab InstaBinder/Layouts): for each
// layout, <id>.idml (the layout page, its slots and caption boxes labelled), <id>.jpg (a preview of its own
// page without the caption placeholders) and <id>.json (its slots and caption boxes). InDesign writes all three
// when a layout is imported; InstaBinder only reads them. Deleting moves them to the Trash through PhotoLab;
// Export PhotoLab Data carries the folder. The shelf in the tools pane shows the library: drop .indd / .idml
// files on it to import, drag a layout into the binder to make a page of it.

import AppKit

final class IBLayoutLibrary {
    static let shared = IBLayoutLibrary()
    static var folder: String { return IBExport.layoutsFolder }

    private(set) var layouts: [IBCustomRef] = []
    private var previews: [String: NSImage] = [:]

    /// Reads the library's .json files (local folder of this Mac).
    func reload() {
        var out: [IBCustomRef] = []
        let names = (try? FileManager.default.contentsOfDirectory(atPath: IBLayoutLibrary.folder)) ?? []
        for n in names where n.hasSuffix(".json") && !n.hasPrefix(".") {
            let p = (IBLayoutLibrary.folder as NSString).appendingPathComponent(n)
            guard let d = FileManager.default.contents(atPath: p), let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any],
                let r = IBCustomRef(json: j) else { continue }
            out.append(r)
        }
        layouts = out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        previews.removeAll()
    }

    func layout(_ id: String) -> IBCustomRef? { return layouts.first { $0.id == id } }

    func preview(_ id: String) -> NSImage? {
        if let p = previews[id] { return p }
        let path = (IBLayoutLibrary.folder as NSString).appendingPathComponent(id + ".jpg")
        guard let img = NSImage(contentsOfFile: path) else { return nil }
        previews[id] = img
        return img
    }

    /// The layout's files that exist (for deleting and exporting).
    func files(_ id: String) -> [String] {
        return ["idml", "jpg", "json"].map { (IBLayoutLibrary.folder as NSString).appendingPathComponent(id + "." + $0) }
            .filter { FileManager.default.fileExists(atPath: $0) }
    }
}

/// The shelf of custom layouts in the tools pane.
final class IBLayoutShelf: NSView, NSDraggingSource {
    static let dragType = NSPasteboard.PasteboardType(rawValue: "com.smp.photolab.instabinder.layout")
    var onImport: (([String]) -> Void)?
    var onDelete: (([String]) -> Void)?
    var onExport: (([String]) -> Void)?
    private(set) var selection = Set<String>()
    private var hot = false { didSet { needsDisplay = true } }
    private var downAt: NSPoint?
    private var downID: String?

    private let cellW: CGFloat = 104, pad: CGFloat = 8, labelH: CGFloat = 14

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([IBGridView.filenamesType, IBGridView.fileURLType])
        autoresizingMask = [.width]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { return true }
    override var acceptsFirstResponder: Bool { return true }

    private var layouts: [IBCustomRef] { return IBLayoutLibrary.shared.layouts }
    private var cellH: CGFloat { return cellW * 612 / 792 + labelH }
    private var columns: Int { return max(1, Int((bounds.width - pad) / (cellW + pad))) }

    private func cellRect(_ i: Int) -> NSRect {
        let c = columns
        return NSRect(x: pad + CGFloat(i % c) * (cellW + pad), y: pad + CGFloat(i / c) * (cellH + pad), width: cellW, height: cellH)
    }

    func reload() {
        selection = selection.intersection(Set(layouts.map { $0.id }))
        if let sv = superview {
            let rows = max(1, (layouts.count + columns - 1) / columns)
            setFrameSize(NSSize(width: sv.bounds.width, height: max(sv.bounds.height, pad + CGFloat(rows) * (cellH + pad))))
        }
        needsDisplay = true
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        reload()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.2, alpha: 1).setFill()
        bounds.fill()
        let accent = PluginKit.shared.color("accent", NSColor.keyboardFocusIndicatorColor)
        if layouts.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
            ("Drop single- or multi-page .indd / .idml layouts here (InDesign imports them). Empty frames are picture slots; a text frame saying \u{201C}caption\u{201D} or \u{201C}custom caption\u{201D} takes the captions." as NSString)
                .draw(with: bounds.insetBy(dx: 10, dy: 10), options: [.usesLineFragmentOrigin], attributes: a)
        }
        for (i, l) in layouts.enumerated() {
            let r = cellRect(i)
            if !r.intersects(dirtyRect) { continue }
            let pr = NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height - labelH)
            NSColor.white.setFill()
            pr.fill()
            if let img = IBRender.usable(IBLayoutLibrary.shared.preview(l.id)) {
                img.draw(in: IBGeometry.place(l.width / max(l.height, 1), in: pr, fill: false), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let k = pr.width / max(l.width, 1)
            NSColor(white: 0.55, alpha: 1).setStroke()
            for sl in l.slots {
                let b = NSBezierPath(rect: NSRect(x: pr.minX + sl.minX * k, y: pr.minY + sl.minY * k, width: sl.width * k, height: sl.height * k))
                b.setLineDash([3, 2], count: 2, phase: 0)
                b.stroke()
            }
            if !l.fitsBinder {
                NSColor(srgbRed: 0.9, green: 0.5, blue: 0.1, alpha: 1).setStroke()
                NSBezierPath(rect: pr.insetBy(dx: 1, dy: 1)).stroke()
            }
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.white]
            (l.name as NSString).draw(with: NSRect(x: r.minX, y: r.maxY - labelH + 1, width: r.width, height: labelH),
                                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a)
            if selection.contains(l.id) {
                accent.setStroke()
                let b = NSBezierPath(rect: r.insetBy(dx: -3, dy: -3))
                b.lineWidth = 2
                b.stroke()
            }
        }
        if hot {
            accent.setStroke()
            let b = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            b.lineWidth = 2
            b.stroke()
        }
    }

    private func index(at p: NSPoint) -> Int? {
        for i in 0..<layouts.count where cellRect(i).contains(p) { return i }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        downAt = p
        guard let i = index(at: p) else { downID = nil; selection = []; needsDisplay = true; return }
        let id = layouts[i].id
        downID = id
        if event.modifierFlags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if !selection.contains(id) {
            selection = [id]
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downAt, let id = downID, let l = IBLayoutLibrary.shared.layout(id) else { return }
        let p = convert(event.locationInWindow, from: nil)
        if hypot(p.x - d.x, p.y - d.y) < 4 { return }
        downAt = nil
        let pb = NSPasteboardItem()
        pb.setString(id, forType: IBLayoutShelf.dragType)
        let item = NSDraggingItem(pasteboardWriter: pb)
        if let i = layouts.firstIndex(where: { $0.id == id }) {
            let r = cellRect(i)
            let img = NSImage(size: r.size, flipped: true) { rr in
                NSColor.white.setFill()
                rr.fill()
                if let pv = IBRender.usable(IBLayoutLibrary.shared.preview(l.id)) { pv.draw(in: rr, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
                return true
            }
            item.setDraggingFrame(r, contents: img)
        }
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? .copy : []
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = index(at: p), !selection.contains(layouts[i].id) { selection = [layouts[i].id]; needsDisplay = true }
        guard !selection.isEmpty else { return }
        let m = NSMenu()
        let del = NSMenuItem(title: selection.count == 1 ? "Delete Layout" : "Delete \(selection.count) Layouts", action: #selector(deleteSelected(_:)), keyEquivalent: "")
        del.target = self
        let exp = NSMenuItem(title: "Export to a Folder\u{2026}", action: #selector(exportSelected(_:)), keyEquivalent: "")
        exp.target = self
        m.addItem(exp)
        m.addItem(del)
        NSMenu.popUpContextMenu(m, with: event, for: self)
    }

    @objc private func deleteSelected(_ s: Any?) { onDelete?(Array(selection)) }
    @objc private func exportSelected(_ s: Any?) { onExport?(Array(selection)) }

    override func keyDown(with event: NSEvent) {
        if let u = event.charactersIgnoringModifiers?.unicodeScalars.first?.value, u == 127 || u == 0xF728, !selection.isEmpty { onDelete?(Array(selection)); return }
        super.keyDown(with: event)
    }

    private func paths(_ info: NSDraggingInfo) -> [String] {
        let pb = info.draggingPasteboard
        var ps: [String] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] { ps = urls.map { $0.path } }
        if ps.isEmpty { ps = pb.propertyList(forType: IBGridView.filenamesType) as? [String] ?? [] }
        return ps.filter { $0.lowercased().hasSuffix(".indd") || $0.lowercased().hasSuffix(".idml") }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { hot = !paths(sender).isEmpty; return hot ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hot = false
        let p = paths(sender)
        if p.isEmpty { return false }
        onImport?(p)
        return true
    }
}
