// IBGrid.swift - InstaBinder: a grid of pages (the binder, and Outs). Pages are drawn as they will print.
// Drags: pages (the selection), or one picture of a multi-picture page when the drag starts on it; drops
// between pages (an insertion line) or on a page's zones (the cell the picture will take is lit). Files
// dropped from PhotoLab or the Finder become pages.

import AppKit

enum IBGridDrag {
    case inside(IBPayload)
    case files([String])
    case layout(String)            // a custom layout from the shelf (release 5)
    case marker(IBMarker)          // alpha.117: a new marker page from the sidebar
}

enum IBGridTarget: Equatable {
    case insert(Int)
    case zone(page: String, zone: IBZone)
}

protocol IBGridHost: AnyObject {
    var binderID: String { get }
    var settings: IBSettings { get }
    var turns: [String: Int] { get }
    func pages(_ list: IBList) -> [IBPage]
    func caption(_ page: IBPage) -> NSAttributedString
    func customCaption(_ page: IBPage) -> NSAttributedString?
    func numbered(_ page: IBPage) -> [NSAttributedString]
    /// alpha.128: a page's captions under each picture (empty: none).
    func shotCaptions(_ page: IBPage) -> [NSAttributedString]
    /// alpha.120: the other Macs that have this page selected (a shared binder).
    func presence(_ pageID: String) -> [String]
    var highlights: [String: IBHighlight] { get }
    func canDropOnPage(_ payload: IBPayload, target: String) -> Bool
    func gridDrop(_ grid: IBGridView, _ drag: IBGridDrag, _ target: IBGridTarget)
    func gridSelectionChanged(_ grid: IBGridView)
    func gridPreview(_ grid: IBGridView)
    func gridDelete(_ grid: IBGridView)
    func gridMenu(_ grid: IBGridView) -> NSMenu?
}

final class IBGridView: NSView, NSDraggingSource {
    static let dragType = NSPasteboard.PasteboardType(rawValue: "com.smp.photolab.instabinder.drag")
    static let filenamesType = NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType")
    static let fileURLType = NSPasteboard.PasteboardType(rawValue: "public.file-url")

    /// alpha.120: a steady colour per Mac name (who-is-where tags).
    static func macColor(_ name: String) -> NSColor {
        let palette: [(CGFloat, CGFloat, CGFloat)] = [(0.85, 0.33, 0.10), (0.13, 0.55, 0.13), (0.55, 0.27, 0.75), (0.10, 0.45, 0.80),
                                                      (0.80, 0.15, 0.45), (0.00, 0.55, 0.55), (0.60, 0.45, 0.05)]
        var h: UInt32 = 5381
        for b in name.utf8 { h = (h &* 33) &+ UInt32(b) }
        let c = palette[Int(h % UInt32(palette.count))]
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
    }
    /// alpha.117: a new placeholder or marker dragged from the sidebar ({kind, path} / {kind, text, color})
    static let newType = NSPasteboard.PasteboardType(rawValue: "com.smp.photolab.instabinder.new")
    /// The page and picture last right-clicked (the menu's Highlight acts on it).
    private(set) var rightClick: (page: String, picture: Int?)?

    weak var host: IBGridHost?
    let list: IBList
    var cellWidth: CGFloat = 320 { didSet { relayout(); needsDisplay = true } }
    private(set) var selection = Set<String>()
    private var anchor: String?
    private var target: IBGridTarget? { didSet { if target != oldValue { needsDisplay = true } } }
    private var targetDrag: IBGridDrag?
    private var down: (point: NSPoint, page: String?, picture: Int?, wasSelected: Bool)?
    private var dragging = false
    var placeholder = "" { didSet { needsDisplay = true } }
    /// alpha.115 (user): the name of the picture under the pointer, at once (no tooltip delay).
    private let tip = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?

    /// alpha.128 (user): 1.7 times the old space between pages - the insertion line is easier to hit.
    private var pad: CGFloat { return max(24, min(41, cellWidth * 0.102)) }
    private var cellHeight: CGFloat { return cellWidth * 612 / 792 }

    init(list: IBList) {
        self.list = list
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        registerForDraggedTypes([IBGridView.dragType, IBGridView.filenamesType, IBGridView.fileURLType, IBLayoutShelf.dragType, IBGridView.newType])
        autoresizingMask = [.width]
        tip.font = NSFont.systemFont(ofSize: 11)
        tip.textColor = NSColor.white
        tip.drawsBackground = true
        tip.backgroundColor = NSColor(white: 0.1, alpha: 0.88)
        tip.isBezeled = false
        tip.isHidden = true
        tip.lineBreakMode = .byTruncatingMiddle
        addSubview(tip)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { return true }
    override var acceptsFirstResponder: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    var pages: [IBPage] { return host?.pages(list) ?? [] }

    // MARK: Layout

    private var columns: Int { return max(1, Int((bounds.width - pad) / (cellWidth + pad))) }

    func cellRect(_ i: Int) -> NSRect {
        let c = columns
        return NSRect(x: pad + CGFloat(i % c) * (cellWidth + pad), y: pad + CGFloat(i / c) * (cellHeight + pad), width: cellWidth, height: cellHeight)
    }

    func relayout() {
        guard let sv = superview else { return }
        let n = pages.count
        let rows = max(1, (n + columns - 1) / columns)
        let h = max(sv.bounds.height, pad + CGFloat(rows) * (cellHeight + pad))
        if frame.width != sv.bounds.width || frame.height != h { setFrameSize(NSSize(width: sv.bounds.width, height: h)) }
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        relayout()
    }

    func reload() {
        let ids = Set(pages.map { $0.id })
        selection = selection.intersection(ids)
        relayout()
        needsDisplay = true
    }

    private func index(at p: NSPoint) -> Int? {
        for i in 0..<pages.count where cellRect(i).contains(p) { return i }
        return nil
    }

    /// The gap nearest `p`: (insertion index, draw the line after the cell before it at a row's end).
    private func insertion(at p: NSPoint) -> Int {
        let n = pages.count, c = columns
        if n == 0 { return 0 }
        let row = max(0, Int(floor((p.y - pad / 2) / (cellHeight + pad))))
        let col = min(c, max(0, Int(floor((p.x - pad / 2) / (cellWidth + pad) + 0.5))))
        return min(n, row * c + col)
    }

    private func toPage(_ p: NSPoint, _ r: NSRect) -> CGPoint {
        let k = 792 / r.width
        return CGPoint(x: (p.x - r.minX) * k, y: (p.y - r.minY) * k)
    }

    private func fromPage(_ q: CGRect, _ r: NSRect) -> NSRect {
        let k = r.width / 792
        return NSRect(x: r.minX + q.minX * k, y: r.minY + q.minY * k, width: q.width * k, height: q.height * k)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        PluginKit.shared.color("background", NSColor(white: 0.18, alpha: 1)).setFill()
        dirtyRect.fill()
        let ps = pages
        guard let host = host else { return }
        let s = host.settings
        if ps.isEmpty && !placeholder.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor]
            let t = placeholder as NSString
            let sz = t.size(withAttributes: a)
            t.draw(at: NSPoint(x: max(8, (bounds.width - sz.width) / 2), y: max(30, (visibleRect.height - sz.height) / 2) + visibleRect.minY), withAttributes: a)
        }
        let accent = PluginKit.shared.color("accent", NSColor.keyboardFocusIndicatorColor)
        for (i, page) in ps.enumerated() {
            let r = cellRect(i)
            if !r.insetBy(dx: -6, dy: -6).intersects(dirtyRect) { continue }
            NSGraphicsContext.saveGraphicsState()
            if page.isMarker { NSShadow().set() } else {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 4
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowColor = NSColor(white: 0, alpha: 0.5)
            shadow.set()
            NSColor.white.setFill()
            r.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: r).addClip()
            let t = NSAffineTransform()
            t.translateX(by: r.minX, yBy: r.minY)
            t.scale(by: r.width / 792)
            t.concat()
            IBRender.draw(page, settings: s, caption: host.caption(page), turns: host.turns, customCaption: host.customCaption(page),
                          highlights: host.highlights, numbered: host.numbered(page), shots: host.shotCaptions(page))
            NSGraphicsContext.restoreGraphicsState()
            // alpha.117: easy to find when small - a page with a placeholder gets a thin double edge, one with a
            // highlighted picture a thick edge of the highlight's colour (screen only)
            if let h = page.images.compactMap({ host.highlights[$0] }).first {
                IBRender.color(IBSwatch.named(h.color)).setStroke()
                let b = NSBezierPath(rect: r.insetBy(dx: -3, dy: -3))
                b.lineWidth = 6
                b.stroke()
            }
            // alpha.120: who else is on this page (a shared binder): a tag per Mac, in its own colour
            var tagX = r.minX + 2
            for name in host.presence(page.id).prefix(3) {
                let col = IBGridView.macColor(name)
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.white]
                let sz = (name as NSString).size(withAttributes: a)
                let tag = NSRect(x: tagX, y: r.minY - 9, width: min(sz.width + 8, r.width - 4), height: sz.height + 2)
                if tag.maxX > r.maxX { break }
                col.setFill()
                NSBezierPath(roundedRect: tag, xRadius: 3, yRadius: 3).fill()
                (name as NSString).draw(with: tag.insetBy(dx: 4, dy: 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a)
                col.setStroke()
                let edge = NSBezierPath(rect: r.insetBy(dx: -1.5, dy: -1.5))
                edge.lineWidth = 2
                edge.stroke()
                tagX = tag.maxX + 3
            }
            if page.images.contains(where: { IBPlaceholder.isPlaceholder($0) }) && page.images.allSatisfy({ host.highlights[$0] == nil }) {
                NSColor(white: 0.85, alpha: 1).setStroke()
                for inset: CGFloat in [-2, -5] {
                    let b = NSBezierPath(rect: r.insetBy(dx: inset, dy: inset))
                    b.lineWidth = 1.5
                    b.stroke()
                }
            }
            if page.images.contains(where: { IBPictures.shared.isMissing($0) }) {
                NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1).setStroke()
                let b = NSBezierPath(rect: r.insetBy(dx: -2, dy: -2))
                b.lineWidth = 3
                b.stroke()
            }
            if selection.contains(page.id) {
                accent.setStroke()
                let b = NSBezierPath(roundedRect: r.insetBy(dx: -5, dy: -5), xRadius: 4, yRadius: 4)
                b.lineWidth = 3
                b.stroke()
            }
            if case .zone(page: let pid, zone: let zone)? = target, pid == page.id { drawZone(zone, on: page, in: r, accent: accent) }
        }
        if case .insert(let at)? = target { drawInsertion(at, accent: accent) }
    }

    private func drawZone(_ zone: IBZone, on page: IBPage, in r: NSRect, accent: NSColor) {
        guard let host = host else { return }
        if case .replace(let k) = zone {
            let geo = IBGeometry.page(page, settings: host.settings, aspect: { IBPictures.shared.aspect($0) }, turns: { host.turns[$0] ?? 0 })
            guard k < geo.slots.count else { return }
            let lit = fromPage(geo.slots[k].frame, r)
            accent.withAlphaComponent(0.35).setFill()
            lit.fill()
            accent.setStroke()
            let b = NSBezierPath(rect: lit.insetBy(dx: 1, dy: 1))
            b.lineWidth = 2
            b.stroke()
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: max(10, r.width / 30)), .foregroundColor: NSColor.white,
                                                    .backgroundColor: accent.withAlphaComponent(0.85)]
            (" replaces this one " as NSString).draw(at: NSPoint(x: lit.minX + 4, y: lit.minY + 4), withAttributes: a)
            return
        }
        if let ref = page.customRef, case .slot(let k) = zone, k < ref.slots.count {
            let lit = fromPage(ref.slots[k], r)
            accent.withAlphaComponent(0.35).setFill()
            lit.fill()
            accent.setStroke()
            let b = NSBezierPath(rect: lit.insetBy(dx: 1, dy: 1))
            b.lineWidth = 2
            b.stroke()
            if k < page.cslots.count && !page.cslots[k].isEmpty {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: max(10, r.width / 30)), .foregroundColor: NSColor.white,
                                                        .backgroundColor: accent.withAlphaComponent(0.85)]
                (" replaces this one " as NSString).draw(at: NSPoint(x: lit.minX + 4, y: lit.minY + 4), withAttributes: a)
            }
            return
        }
        let incoming = "\u{1}incoming"
        let res = IBDrop.apply(page.layout, page.images, zone, incoming)
        guard res.newIndex >= 0 else { return }
        var aspects = res.items.map { IBPictures.shared.aspect($0) }
        if case .inside(let pl)? = targetDrag, let a = incomingAspect(pl) { aspects[res.newIndex] = a }
        var probe = page
        probe.layout = res.layout
        probe.images = res.items
        let geo = IBGeometry.page(res.layout, aspects: aspects, fill: probe.fills(host.settings), spec: host.settings.spec)
        guard res.newIndex < geo.slots.count else { return }
        let lit = fromPage(geo.slots[res.newIndex].frame, r)
        accent.withAlphaComponent(0.35).setFill()
        lit.fill()
        accent.setStroke()
        let b = NSBezierPath(rect: lit.insetBy(dx: 1, dy: 1))
        b.lineWidth = 2
        b.stroke()
        if res.spill != nil {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: max(10, r.width / 30)), .foregroundColor: NSColor.white,
                                                    .backgroundColor: accent.withAlphaComponent(0.85)]
            (" replaces this one " as NSString).draw(at: NSPoint(x: lit.minX + 4, y: lit.minY + 4), withAttributes: a)
        }
    }

    private func incomingAspect(_ pl: IBPayload) -> CGFloat? {
        guard let host = host else { return nil }
        let all = host.pages(.main) + host.pages(.outs)
        switch pl {
        case .pages(let ids):
            guard let p = all.first(where: { $0.id == ids.first }), let img = p.images.first else { return nil }
            return IBPictures.shared.aspect(img)
        case .image(page: let pid, index: let idx):
            guard let p = all.first(where: { $0.id == pid }), idx < p.images.count else { return nil }
            return IBPictures.shared.aspect(p.images[idx])
        case .fresh(let path):
            return IBPictures.shared.aspect(path)
        }
    }

    private func drawInsertion(_ at: Int, accent: NSColor) {
        let n = pages.count
        var x: CGFloat, y: CGFloat
        if n == 0 {
            x = pad / 2; y = pad
        } else if at >= n || (at % columns == 0 && at > 0 && lastInsertAfterRowEnd) {
            let r = cellRect(max(0, at - 1))
            x = r.maxX + pad / 2; y = r.minY
        } else {
            let r = cellRect(at)
            x = r.minX - pad / 2; y = r.minY
        }
        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: x - 2, y: y - 4, width: 4, height: cellHeight + 8), xRadius: 2, yRadius: 2).fill()
    }

    private var lastInsertAfterRowEnd = false

    // MARK: The picture's name under the pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = index(at: p), let host = host else { tip.isHidden = true; return }
        let page = pages[i]
        var name: String? = nil
        if page.images.count == 1 && !page.isCustom {
            name = page.images[0]
        } else if let k = IBRender.picture(at: toPage(p, cellRect(i)), of: page, settings: host.settings, turns: host.turns), k < page.images.count {
            name = page.images[k]
        }
        guard let n = name else { tip.isHidden = true; return }
        var t = IBPlaceholder.isPlaceholder(n) ? "Placeholder: " + IBPlaceholder.displayName(n) : IBNames.base(n)
        if IBPictures.shared.isMissing(n) { t += "  (missing)" }
        if let h = host.highlights[n] { t += "  \u{2014} " + (h.text.isEmpty ? "highlighted" : h.text.replacingOccurrences(of: "\n", with: " / ")) }
        tip.stringValue = " " + t + " "
        tip.sizeToFit()
        var f = tip.frame
        f.size.width = min(f.width, max(80, visibleRect.width - 20))
        f.origin = NSPoint(x: min(p.x + 14, visibleRect.maxX - f.width - 4), y: min(p.y + 18, visibleRect.maxY - f.height - 4))
        tip.frame = f
        tip.isHidden = false
    }

    override func mouseExited(with event: NSEvent) { tip.isHidden = true }

    // MARK: Selection and keys

    func select(_ ids: Set<String>, scrollTo: String? = nil) {
        selection = ids
        anchor = scrollTo ?? ids.first
        needsDisplay = true
        if let s = scrollTo, let i = pages.firstIndex(where: { $0.id == s }) { scrollToVisible(cellRect(i).insetBy(dx: -pad, dy: -pad)) }
        host?.gridSelectionChanged(self)
    }

    var selectedIDsInOrder: [String] { return pages.map { $0.id }.filter { selection.contains($0) } }

    override func selectAll(_ sender: Any?) { select(Set(pages.map { $0.id })) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let ps = pages
        guard let i = index(at: p) else {
            down = nil
            if !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.shift) { select([]) }
            return
        }
        let id = ps[i].id
        if event.clickCount == 2 { select([id]); host?.gridPreview(self); return }
        let wasSelected = selection.contains(id)
        if event.modifierFlags.contains(.command) {
            var s = selection
            if wasSelected { s.remove(id) } else { s.insert(id) }
            selection = s; anchor = id; needsDisplay = true
            host?.gridSelectionChanged(self)
        } else if event.modifierFlags.contains(.shift), let a = anchor, let ai = ps.firstIndex(where: { $0.id == a }) {
            let lo = min(ai, i), hi = max(ai, i)
            selection = Set(ps[lo...hi].map { $0.id }); needsDisplay = true
            host?.gridSelectionChanged(self)
        } else if !wasSelected {
            select([id])
        }
        var pic: Int? = nil
        if ps[i].images.count > 1, let h = host { pic = IBRender.picture(at: toPage(p, cellRect(i)), of: ps[i], settings: h.settings, turns: h.turns) }
        down = (p, id, pic, wasSelected)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        tip.isHidden = true
        guard let d = down, let pid = d.page, !dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        if hypot(p.x - d.point.x, p.y - d.point.y) < 4 { return }
        dragging = true
        let payload: IBPayload
        if let pic = d.picture, !event.modifierFlags.contains(.command) {
            payload = .image(page: pid, index: pic)
        } else {
            if !selection.contains(pid) { select([pid]) }
            payload = .pages(selectedIDsInOrder)
        }
        beginDrag(payload, event: event)
    }

    override func mouseUp(with event: NSEvent) {
        if let d = down, !dragging, d.wasSelected, let id = d.page, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift), selection.count > 1 {
            select([id])
        }
        down = nil
        dragging = false
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        tip.isHidden = true
        if let i = index(at: p), let h = host {
            let pg = pages[i]
            let k = pg.images.count == 1 && !pg.isCustom ? 0 : IBRender.picture(at: toPage(p, cellRect(i)), of: pg, settings: h.settings, turns: h.turns)
            rightClick = (pg.id, k)
        } else {
            rightClick = nil
        }
        if let i = index(at: p), !selection.contains(pages[i].id) { select([pages[i].id]) }
        if let m = host?.gridMenu(self) { NSMenu.popUpContextMenu(m, with: event, for: self) }
    }

    override func keyDown(with event: NSEvent) {
        let ps = pages
        let chars = event.charactersIgnoringModifiers ?? ""
        if chars == " " { host?.gridPreview(self); return }
        if let u = chars.unicodeScalars.first?.value, u == 127 || u == 0xF728 { host?.gridDelete(self); return }
        let cur = anchor.flatMap { a in ps.firstIndex { $0.id == a } }
        var next: Int? = nil
        if let u = chars.unicodeScalars.first?.value {
            switch u {
            case 0xF702: next = (cur ?? 1) - 1                  // left
            case 0xF703: next = (cur ?? -1) + 1                 // right
            case 0xF700: next = (cur ?? columns) - columns      // up
            case 0xF701: next = (cur ?? -columns) + columns     // down
            default: break
            }
        }
        if let n = next {
            if !ps.isEmpty { let k = min(max(n, 0), ps.count - 1); select([ps[k].id], scrollTo: ps[k].id) }
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Dragging out

    private func beginDrag(_ payload: IBPayload, event: NSEvent) {
        guard let host = host else { return }
        var j: [String: Any] = ["binder": host.binderID]
        var images: [(IBPage, NSRect)] = []
        let ps = pages
        switch payload {
        case .pages(let ids):
            j["pages"] = ids
            for id in ids.prefix(6) { if let i = ps.firstIndex(where: { $0.id == id }) { images.append((ps[i], cellRect(i))) } }
        case .image(page: let pid, index: let idx):
            j["page"] = pid
            j["index"] = idx
            if let i = ps.firstIndex(where: { $0.id == pid }) {
                var single = IBPage(image: ps[i].images[idx])
                single.id = "drag"
                let r = cellRect(i)
                images.append((single, NSRect(x: r.minX, y: r.minY, width: r.width * 0.6, height: r.height * 0.6)))
            }
        case .fresh:
            return
        }
        // alpha.117 (user): a small picture under the pointer, so the drop zones and lines stay visible
        let mp = convert(event.locationInWindow, from: nil)
        images = images.enumerated().map { pair -> (IBPage, NSRect) in
            let k = CGFloat(pair.offset)
            return (pair.element.0, NSRect(x: mp.x - 16 + k * 4, y: mp.y - 12 + k * 4, width: 32, height: 32 * 612 / 792))
        }
        guard let data = try? JSONSerialization.data(withJSONObject: j, options: []), let text = String(data: data, encoding: .utf8) else { return }
        var items: [NSDraggingItem] = []
        for (k, (page, rect)) in images.enumerated() {
            let pb = NSPasteboardItem()
            if k == 0 { pb.setString(text, forType: IBGridView.dragType) } else { pb.setString("", forType: NSPasteboard.PasteboardType(rawValue: "com.smp.photolab.instabinder.more")) }
            let item = NSDraggingItem(pasteboardWriter: pb)
            let s = host.settings
            let cap = host.caption(page)
            let cc = host.customCaption(page)
            let tu = host.turns
            let hl = host.highlights
            let img = NSImage(size: rect.size, flipped: true) { r in
                let t = NSAffineTransform()
                t.scale(by: r.width / 792)
                t.concat()
                IBRender.draw(page, settings: s, caption: cap, turns: tu, customCaption: cc, highlights: hl)
                return true
            }
            item.setDraggingFrame(rect, contents: img)
            items.append(item)
        }
        if items.isEmpty { return }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? .move : []
    }

    // MARK: Dropping in

    private func drag(from info: NSDraggingInfo) -> IBGridDrag? {
        let pb = info.draggingPasteboard
        if let id = pb.string(forType: IBLayoutShelf.dragType), !id.isEmpty { return list == .main ? .layout(id) : nil }
        if let s = pb.string(forType: IBGridView.newType), let d = s.data(using: .utf8),
            let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] {
            if (j["kind"] as? String) == "placeholder", let path = j["path"] as? String, IBPlaceholder.isPlaceholder(path) { return .inside(.fresh(path)) }
            if (j["kind"] as? String) == "marker" { return list != .main ? nil : .marker(IBMarker(text: j["text"] as? String ?? "", color: j["color"] as? String ?? "yellow")) }
            return nil
        }
        if let s = pb.string(forType: IBGridView.dragType), let d = s.data(using: .utf8),
            let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] {
            guard (j["binder"] as? String) == host?.binderID else { return nil }   // another binder's pages: not here
            if let ids = j["pages"] as? [String] { return .inside(.pages(ids)) }
            if let pid = j["page"] as? String, let idx = (j["index"] as? NSNumber)?.intValue { return .inside(.image(page: pid, index: idx)) }
            return nil
        }
        var paths: [String] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            paths = urls.map { $0.path }
        } else {
            paths = pb.propertyList(forType: IBGridView.filenamesType) as? [String] ?? []
        }
        return paths.isEmpty ? nil : .files(paths)
    }

    private func computeTarget(_ info: NSDraggingInfo) -> IBGridTarget? {
        guard let d = drag(from: info), let host = host else { return nil }
        targetDrag = d
        let p = convert(info.draggingLocation, from: nil)
        autoscrollNear(p)
        if case .files(let paths) = d, paths.count == 1, IBNames.isPicture(IBNames.base(paths[0])), let i = index(at: p) {
            // a picture from PhotoLab dropped on a placeholder or a highlighted picture takes its place
            let page = pages[i]
            if !page.isMarker, let k = IBRender.picture(at: toPage(p, cellRect(i)), of: page, settings: host.settings, turns: host.turns),
                k < page.images.count, IBPlaceholder.isPlaceholder(page.images[k]) || host.highlights[page.images[k]] != nil {
                return .zone(page: page.id, zone: .replace(k))
            }
        }
        if case .inside(let pl) = d, let i = index(at: p) {
            let page = pages[i]
            // a placeholder or a highlighted picture under the pointer: the picture takes its place
            if host.canDropOnPage(pl, target: page.id),
                let k = IBRender.picture(at: toPage(p, cellRect(i)), of: page, settings: host.settings, turns: host.turns), k < page.images.count,
                IBPlaceholder.isPlaceholder(page.images[k]) || host.highlights[page.images[k]] != nil {
                return .zone(page: page.id, zone: .replace(k))
            }
            if let ref = page.customRef, host.canDropOnPage(pl, target: page.id) {
                // the slot under the pointer, else the nearest one
                let q = toPage(p, cellRect(i))
                let k = ref.slots.firstIndex(where: { $0.contains(q) })
                    ?? ref.slots.indices.min(by: { hypot(ref.slots[$0].midX - q.x, ref.slots[$0].midY - q.y) < hypot(ref.slots[$1].midX - q.x, ref.slots[$1].midY - q.y) }) ?? 0
                return .zone(page: page.id, zone: .slot(k))
            }
            if host.canDropOnPage(pl, target: page.id) {
                let alt = NSEvent.modifierFlags.contains(.option)
                return .zone(page: page.id, zone: IBDrop.zone(page.layout, at: toPage(p, cellRect(i)).applying(CGAffineTransform(scaleX: 1 / 792, y: 1 / 612)), alt: alt))
            }
        }
        let at = insertion(at: p)
        let c = columns
        let col = min(c, max(0, Int(floor((p.x - pad / 2) / (cellWidth + pad) + 0.5))))
        lastInsertAfterRowEnd = col == c
        return .insert(at)
    }

    private func autoscrollNear(_ p: NSPoint) {
        let v = visibleRect
        var dy: CGFloat = 0
        if p.y < v.minY + 30 { dy = -24 } else if p.y > v.maxY - 30 { dy = 24 }
        if dy != 0 { scroll(NSPoint(x: v.minX, y: min(max(0, v.minY + dy), max(0, bounds.height - v.height)))) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        target = computeTarget(sender)
        guard target != nil, let d = targetDrag else { return [] }
        if case .files = d { return .copy }
        if case .layout = d { return .copy }
        if case .marker = d { return .copy }
        if case .inside(.fresh) = d { return .copy }
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { target = nil; targetDrag = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let t = computeTarget(sender)
        let d = targetDrag
        target = nil
        targetDrag = nil
        guard let tt = t, let dd = d else { return false }
        host?.gridDrop(self, dd, tt)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) { target = nil; targetDrag = nil }
}
