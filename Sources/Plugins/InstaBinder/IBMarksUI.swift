// IBMarksUI.swift - InstaBinder alpha.117: the swatch row (placeholders, markers, highlights) and the boxes
// dragged from the sidebar into the binder (a new placeholder, a new marker).

import AppKit

/// Nine colour squares; one is chosen.
final class IBSwatchRow: NSView {
    var selected = "white" { didSet { needsDisplay = true } }
    var onChange: ((String) -> Void)?
    private let size: CGFloat = 20, gap: CGFloat = 5

    override var isFlipped: Bool { return true }
    override var intrinsicContentSize: NSSize {
        let n = CGFloat(IBSwatch.all.count)
        return NSSize(width: n * size + (n - 1) * gap + 4, height: size + 4)
    }

    private func rect(_ i: Int) -> NSRect { return NSRect(x: 2 + CGFloat(i) * (size + gap), y: 2, width: size, height: size) }

    override func draw(_ dirtyRect: NSRect) {
        for (i, sw) in IBSwatch.all.enumerated() {
            let r = rect(i)
            IBRender.color(sw).setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            NSColor(white: 0.5, alpha: 0.8).setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3).stroke()
            if sw.name == selected {
                let ring = NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4)
                ring.lineWidth = 2
                NSColor.keyboardFocusIndicatorColor.setStroke()
                ring.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for (i, sw) in IBSwatch.all.enumerated() where rect(i).insetBy(dx: -2, dy: -2).contains(p) {
            selected = sw.name
            onChange?(sw.name)
            return
        }
    }
}

/// A box in the sidebar to drag into the binder: a new placeholder or a new marker, with the text and colour set
/// above it. `payload` makes the drag's description when the drag starts.
final class IBNewTile: NSView, NSDraggingSource {
    let kind: String
    var color = "white" { didSet { needsDisplay = true } }
    var vertical = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var text = "" { didSet { needsDisplay = true } }
    var payload: (() -> [String: Any]?)?
    private var down: NSPoint?

    init(kind: String) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: 96, height: 72))
        toolTip = kind == "marker"
            ? "Drag between pages: marks a spot in the sequence (not exported, not counted)"
            : "Drag into the binder like a picture: a picture still to come (exported with its text). Drop a picture on it to replace it."
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { return true }
    override var intrinsicContentSize: NSSize { return NSSize(width: 104, height: 76) }

    private var box: NSRect {
        let b = bounds.insetBy(dx: 4, dy: 4)
        if kind == "marker" { return b }
        // a placeholder's shape: 3:2 across or upright
        let a: CGFloat = vertical ? 2.0 / 3.0 : 1.5
        var w = b.width, h = w / a
        if h > b.height { h = b.height; w = h * a }
        return NSRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        let sw = IBSwatch.named(color)
        let r = box
        let fam = "Helvetica"
        if kind == "marker" {
            IBRender.color(sw, 0.5).setFill()
            r.fill()
            let b = NSBezierPath(rect: r.insetBy(dx: 2, dy: 2))
            b.lineWidth = 3
            b.setLineDash([8, 5], count: 2, phase: 0)
            IBRender.color(sw).setStroke()
            b.stroke()
            IBRender.fitText(text.isEmpty ? "Marker" : text, in: r.insetBy(dx: 6, dy: 6), family: fam, color: sw.lightText ? .white : .black)
        } else {
            IBRender.color(sw).setFill()
            r.fill()
            NSColor(white: 0.55, alpha: 1).setStroke()
            let e1 = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)); e1.lineWidth = 1; e1.stroke()
            IBRender.fitText(text.isEmpty ? "Placeholder" : text, in: r, family: fam, color: sw.lightText ? .white : .black)
        }
    }

    override func mouseDown(with event: NSEvent) { down = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let d = down, hypot(p.x - d.x, p.y - d.y) > 3, let j = payload?(),
            let data = try? JSONSerialization.data(withJSONObject: j, options: []), let s = String(data: data, encoding: .utf8) else { return }
        down = nil
        let pb = NSPasteboardItem()
        pb.setString(s, forType: IBGridView.newType)
        let item = NSDraggingItem(pasteboardWriter: pb)
        // small, under the pointer (user: the drop lines and zones stay visible)
        let r = box
        let img = NSImage(size: r.size, flipped: true) { [weak self] _ in
            guard let me = self else { return false }
            let t = NSAffineTransform()
            t.translateX(by: -r.minX, yBy: -r.minY)
            t.concat()
            me.draw(me.bounds)
            return true
        }
        let w: CGFloat = 32, h = 32 * r.height / max(1, r.width)
        item.setDraggingFrame(NSRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), contents: img)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? .copy : []
    }
}

/// alpha.118 (user): an explanation that wraps onto more lines as the tools pane gets narrower or wider (never
/// cut short, never widening the pane).
final class IBWrapLabel: NSTextField {
    convenience init(_ s: String) {
        self.init(wrappingLabelWithString: s)
        font = NSFont.systemFont(ofSize: 11)
        textColor = .secondaryLabelColor
        lineBreakMode = .byWordWrapping
        setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        preferredMaxLayoutWidth = 200
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        if w > 20 && abs(preferredMaxLayoutWidth - w) > 0.5 {
            preferredMaxLayoutWidth = w
            invalidateIntrinsicContentSize()
        }
    }
}
