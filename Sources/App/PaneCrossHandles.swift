// PaneCrossHandles.swift - alpha.156 (user): where a divider of a window's pane tree meets a divider at right
// angles to it (a T, or a cross where four panes meet), a handle that moves both dividers at once - the panes
// around it are reshaped together. A transparent layer over the pane area: only its handles take clicks.

import AppKit

final class PaneCrossHandles: NSView {
    /// The pane tree's split views (the window controller's); the handles are worked out from them.
    var splits: () -> [NSSplitView] = { [] }
    /// A divider position kept within what the window controller allows (the panes' minimum sizes).
    var clamp: (NSSplitView, Int, CGFloat) -> CGFloat = { $2 }

    struct Member { weak var split: NSSplitView?; let index: Int }

    private var handles: [Handle] = []
    private var refreshQueued = false
    static let size: CGFloat = 14

    override var isFlipped: Bool { return true }

    /// Only a handle takes a click; everything else goes to the panes under this layer.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        for h in handles where !h.isHidden && h.frame.contains(p) { return h }
        return nil
    }

    func scheduleRefresh() {
        if refreshQueued { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshQueued = false
            self?.refresh()
        }
    }

    /// The handles where they are now (after a layout change, a divider drag or a window resize).
    func refresh() {
        let points = PaneCrossHandles.junctions(splits(), in: self)
        while handles.count < points.count {
            let h = Handle(frame: .zero)
            h.owner = self
            addSubview(h)
            handles.append(h)
        }
        for (i, h) in handles.enumerated() {
            if i < points.count {
                let p = points[i]
                let s = PaneCrossHandles.size
                h.frame = NSRect(x: p.0.x - s / 2, y: p.0.y - s / 2, width: s, height: s)
                h.members = p.1
                h.isHidden = false
            } else {
                h.isHidden = true
                h.members = []
            }
        }
        window?.invalidateCursorRects(for: self)
    }

    /// Every point where a divider of a split meets the divider of a child split at right angles to it, in this
    /// view's coordinates, with the dividers that meet there. Two children's dividers that line up across the
    /// parent's divider (within 5 points) make one cross: all three move together.
    static func junctions(_ splits: [NSSplitView], in view: NSView) -> [(NSPoint, [Member])] {
        var out: [(NSPoint, [Member])] = []
        let known = Set(splits.map { ObjectIdentifier($0) })
        for sv in splits {
            let k = sv.subviews.count
            guard k >= 2, sv.window != nil else { continue }
            for i in 0..<(k - 1) {
                let a = sv.subviews[i].frame, b = sv.subviews[i + 1].frame
                // the divider's line across the split (sv's own coordinates)
                let line = sv.isVertical ? (a.maxX + b.minX) / 2 : (a.maxY + b.minY) / 2
                let lineP = sv.convert(sv.isVertical ? NSPoint(x: line, y: 0) : NSPoint(x: 0, y: line), to: view)
                var found: [(CGFloat, Member)] = []          // along the divider, in view's coordinates
                for child in [sv.subviews[i], sv.subviews[i + 1]] {
                    guard let c = child as? NSSplitView, known.contains(ObjectIdentifier(c)), c.isVertical != sv.isVertical,
                          c.subviews.count >= 2 else { continue }
                    for j in 0..<(c.subviews.count - 1) {
                        let ca = c.subviews[j].frame, cb = c.subviews[j + 1].frame
                        let cl = c.isVertical ? (ca.maxX + cb.minX) / 2 : (ca.maxY + cb.minY) / 2
                        let cp = c.convert(c.isVertical ? NSPoint(x: cl, y: 0) : NSPoint(x: 0, y: cl), to: view)
                        found.append((c.isVertical ? cp.x : cp.y, Member(split: c, index: j)))
                    }
                }
                found.sort { $0.0 < $1.0 }
                var groups: [(CGFloat, [Member])] = []
                for f in found {
                    if let last = groups.last, abs(last.0 - f.0) <= 5 {
                        groups[groups.count - 1].1.append(f.1)
                    } else {
                        groups.append((f.0, [f.1]))
                    }
                }
                for g in groups {
                    let pt = sv.isVertical ? NSPoint(x: lineP.x, y: g.0) : NSPoint(x: g.0, y: lineP.y)
                    out.append((pt, [Member(split: sv, index: i)] + g.1))
                }
            }
        }
        return out
    }

    /// Moves every divider of a handle to the mouse: the parent's first (it moves the children), then each child's.
    fileprivate func drag(_ members: [Member], to event: NSEvent) {
        for m in members {
            guard let sv = m.split, m.index < sv.subviews.count - 1 else { continue }
            let p = sv.convert(event.locationInWindow, from: nil)
            let along = (sv.isVertical ? p.x : p.y) - sv.dividerThickness / 2
            sv.setPosition(clamp(sv, m.index, along), ofDividerAt: m.index)
        }
    }

    final class Handle: NSView {
        weak var owner: PaneCrossHandles?
        var members: [Member] = []
        private var hover = false
        private var dragging = false
        private var area: NSTrackingArea?

        override var isFlipped: Bool { return true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let a = area { removeTrackingArea(a) }
            let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }
        override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: dragging ? .closedHand : .openHand) }

        override func draw(_ dirtyRect: NSRect) {
            let on = hover || dragging
            let d: CGFloat = on ? 10 : 6
            let r = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
            let path = NSBezierPath(ovalIn: r)
            (on ? NSColor.controlAccentColorCompat : ThemeManager.shared.separator.withAlphaComponent(0.9)).setFill()
            path.fill()
            if on {
                NSColor.white.withAlphaComponent(0.9).setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
        }

        override func mouseDown(with event: NSEvent) {
            dragging = true
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            NSCursor.closedHand.push()
            defer {
                NSCursor.pop()
                dragging = false
                needsDisplay = true
                owner?.refresh()
            }
            // the drag is tracked here, so the panes under the handle never see it
            while let e = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if e.type == .leftMouseUp { break }
                owner?.drag(members, to: e)
                owner?.refresh()
            }
        }
    }
}
