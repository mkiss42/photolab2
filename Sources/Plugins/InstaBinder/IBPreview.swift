// IBPreview.swift - InstaBinder: Space shows the page large (2048 px pictures from PhotoLab). Arrow keys go
// through the pages of the grid it was opened from; Esc or Space closes it.

import AppKit

final class IBPreviewView: NSView {
    weak var host: IBGridHost?
    var page: IBPage? { didSet { needsDisplay = true } }
    var onKey: ((NSEvent) -> Bool)?

    override var isFlipped: Bool { return true }
    override var acceptsFirstResponder: Bool { return true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.12, alpha: 1).setFill()
        bounds.fill()
        guard let p = page, let host = host else { return }
        let inset = bounds.insetBy(dx: 24, dy: 24)
        var w = inset.width, h = w * 612 / 792
        if h > inset.height { h = inset.height; w = h * 792 / 612 }
        let r = NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: r).addClip()
        let t = NSAffineTransform()
        t.translateX(by: r.minX, yBy: r.minY)
        t.scale(by: w / 792)
        t.concat()
        IBRender.draw(p, settings: host.settings, caption: host.caption(p), turns: host.turns, large: true, customCaption: host.customCaption(p),
                      highlights: host.highlights, numbered: host.numbered(p), shots: host.shotCaptions(p))
        NSGraphicsContext.restoreGraphicsState()
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

final class IBPreview: NSObject, NSWindowDelegate {
    static let shared = IBPreview()
    private var window: NSWindow?
    private let view = IBPreviewView(frame: NSRect(x: 0, y: 0, width: 1100, height: 850))
    private weak var grid: IBGridView?
    private var pageID: String?

    var isOpen: Bool { return window?.isVisible ?? false }

    func show(from grid: IBGridView, host: IBGridHost) {
        guard let id = grid.selectedIDsInOrder.first ?? grid.pages.first?.id else { return }
        if isOpen && pageID == id { close(); return }
        self.grid = grid
        view.host = host
        pageID = id
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 850), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = view
            w.delegate = self
            w.setFrameAutosaveName("InstaBinderPreview")
            if w.frame.origin == .zero { w.center() }
            view.onKey = { [weak self] e in self?.key(e) ?? false }
            window = w
        }
        refresh()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(view)
    }

    func refresh() {
        guard let g = grid, let id = pageID else { return }
        let ps = g.pages
        guard let i = ps.firstIndex(where: { $0.id == id }) else { close(); return }
        view.page = ps[i]
        window?.title = "Page \(i + 1) of \(ps.count)" + (g.list == .outs ? " (Outs)" : "")
    }

    func redraw() { if isOpen { refresh(); view.needsDisplay = true } }

    func close() { window?.orderOut(nil) }

    private func key(_ e: NSEvent) -> Bool {
        guard let g = grid else { return false }
        let ch = e.charactersIgnoringModifiers ?? ""
        let u = ch.unicodeScalars.first?.value ?? 0
        if ch == " " || u == 27 { close(); g.window?.makeKeyAndOrderFront(nil); return true }
        let step: Int
        switch u {
        case 0xF702, 0xF700: step = -1
        case 0xF703, 0xF701: step = 1
        default: return false
        }
        let ps = g.pages
        guard let id = pageID, let i = ps.firstIndex(where: { $0.id == id }) else { return true }
        let n = min(max(i + step, 0), ps.count - 1)
        pageID = ps[n].id
        g.select([ps[n].id], scrollTo: ps[n].id)
        refresh()
        return true
    }
}
