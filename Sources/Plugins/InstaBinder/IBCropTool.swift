// IBCropTool.swift - InstaBinder release 3: the crop tool (docs/INSTABINDER.md section 10). The selected
// pages in a filmstrip at the bottom; the page being cropped above it.
//  - A one-picture page: the whole picture with its crop box. Drag the box's edges or corners (size) or its
//    middle (position); edges snap to the picture's edges within 3 px. Picture size scales the picture behind
//    the box (about the picture's centre); W / H / X / Y are the box in % of the picture.
//  - A multi-picture page: the page with every picture in its frame; the one being worked on is clear, the
//    others dimmed. Drag a frame's edges (its neighbour's edge follows, keeping the gap; edges snap to the
//    default layout within 3 px) or the picture inside it (snaps to the frame's edges). Picture size scales
//    it about the frame's centre; W / H / X / Y are the frame in inches.
// Arrow keys or the little arrows: fine steps; Shift: coarse. Rotate turns the picture a quarter. OK keeps every
// change as one Undo step; Cancel drops them.

import AppKit

final class IBCropTool: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    static let shared = IBCropTool()

    private var window: NSWindow?
    private let canvas = IBCropCanvas(frame: NSRect(x: 0, y: 0, width: 900, height: 560))
    private let strip = IBCropStrip(frame: NSRect(x: 0, y: 0, width: 900, height: 100))
    private var fields: [NSTextField] = []
    private var steppers: [NSStepper] = []
    private var unitLabels: [NSTextField] = []
    private let hint = NSTextField(labelWithString: "")
    private let fitButton = NSButton(title: "Fit in Frame", target: nil, action: nil)
    private let fillButton = NSButton(title: "Fill Frame", target: nil, action: nil)

    // The work: copies of the pages and the turns; given back on OK.
    private(set) var settings = IBSettings()
    private(set) var pages: [IBPage] = []
    private(set) var turns: [String: Int] = [:]
    private var original: (pages: [IBPage], turns: [String: Int]) = ([], [:])
    private(set) var current = 0
    var active = 0
    private var onCommit: (([IBPage], [String: Int]) -> Void)?
    /// alpha.128 (user): every change in the crop tool can be undone (Cmd-Z) until OK or Cancel.
    private let undo = UndoManager()
    /// alpha.128 (user): W and H, X and Y linked (padlocks).
    private let sizeLock = NSButton(frame: .zero)
    private let posLock = NSButton(frame: .zero)

    var isOpen: Bool { return window?.isVisible ?? false }
    var page: IBPage { return pages[current] }
    var isSingle: Bool { return !page.isCustom && page.images.count == 1 }
    /// A custom layout's frames are the layout's: its pictures are only moved and scaled.
    var framesFixed: Bool { return page.isCustom }

    func open(pages ps: [IBPage], turns t: [String: Int], settings s: IBSettings, commit: @escaping ([IBPage], [String: Int]) -> Void) {
        guard !ps.isEmpty else { return }
        if isOpen && !(pages == original.pages && turns == original.turns) {
            let a = PluginAlert()
            a.messageText = "The crop tool is open with changes"
            a.informativeText = "Click OK or Cancel there first."
            a.runModal()
            window?.makeKeyAndOrderFront(nil)
            return
        }
        pages = ps
        turns = t
        original = (ps, t)
        settings = s
        current = 0
        active = 0
        onCommit = commit
        undo.removeAllActions()
        if window == nil { build() }
        reload()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
    }

    func redraw() { if isOpen { canvas.needsDisplay = true; strip.needsDisplay = true } }

    // MARK: Window

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 820), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Crop"
        w.minSize = NSSize(width: 1000, height: 600)
        w.isReleasedWhenClosed = false
        w.delegate = self
        let content = w.contentView!
        let W = content.bounds.width, H = content.bounds.height
        strip.frame = NSRect(x: 0, y: 0, width: W, height: 104)
        strip.autoresizingMask = [.width, .maxYMargin]
        strip.tool = self
        content.addSubview(strip)

        let bar = NSView(frame: NSRect(x: 0, y: 104, width: W, height: 90))
        bar.autoresizingMask = [.width, .maxYMargin]
        // Picture size, then W / H and X / Y each in a box with a padlock between them (alpha.128, user)
        func fieldSet(_ i: Int, _ name: String, in v: NSView, x x0: CGFloat, y: CGFloat) -> CGFloat {
            var x = x0
            let l = NSTextField(labelWithString: name)
            l.frame = NSRect(x: x, y: y + 2, width: i == 0 ? 80 : 16, height: 18)
            v.addSubview(l)
            x += i == 0 ? 82 : 18
            let f = NSTextField(frame: NSRect(x: x, y: y, width: 64, height: 22))
            f.tag = i
            f.alignment = .right
            f.delegate = self
            f.target = self
            f.action = #selector(fieldChanged(_:))
            f.cell?.sendsActionOnEndEditing = true
            v.addSubview(f)
            fields.append(f)
            x += 66
            let st = NSStepper(frame: NSRect(x: x, y: y - 2, width: 19, height: 26))
            st.tag = i
            st.minValue = -1_000_000
            st.maxValue = 1_000_000
            st.increment = 1
            st.integerValue = 0
            st.valueWraps = false
            st.target = self
            st.action = #selector(stepped(_:))
            v.addSubview(st)
            steppers.append(st)
            x += 21
            let u = NSTextField(labelWithString: "%")
            u.frame = NSRect(x: x, y: y + 2, width: 24, height: 18)
            u.textColor = .secondaryLabelColor
            v.addSubview(u)
            unitLabels.append(u)
            return x + 26
        }
        func group(_ title: String, _ a: Int, _ an: String, _ b: Int, _ bn: String, lock: NSButton, x: CGFloat) -> CGFloat {
            let box = NSBox(frame: NSRect(x: x, y: 40, width: 334, height: 48))
            box.title = title
            box.titleFont = NSFont.systemFont(ofSize: 10)
            box.contentViewMargins = NSSize(width: 6, height: 2)
            let v = box.contentView ?? box
            var cx = fieldSet(a, an, in: v, x: 4, y: 6)
            lock.frame = NSRect(x: cx - 2, y: 6, width: 22, height: 22)
            lock.setButtonType(.toggle)
            lock.bezelStyle = .regularSquare
            lock.isBordered = false
            lock.imagePosition = .imageOnly
            lock.image = NSImage(named: NSImage.lockUnlockedTemplateName)
            lock.alternateImage = NSImage(named: NSImage.lockLockedTemplateName)
            lock.toolTip = "Linked: changing one changes the other (" + an + " and " + bn + ")"
            v.addSubview(lock)
            cx += 24
            _ = fieldSet(b, bn, in: v, x: cx, y: 6)
            bar.addSubview(box)
            return x + 342
        }
        var x = fieldSet(0, "Picture size", in: bar, x: 12, y: 48)
        x = group("Size", 1, "W", 2, "H", lock: sizeLock, x: x)
        _ = group("Position", 3, "X", 4, "Y", lock: posLock, x: x)
        hint.frame = NSRect(x: 12, y: 30, width: W - 24, height: 14)
        hint.autoresizingMask = [.width]
        hint.textColor = .secondaryLabelColor
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.lineBreakMode = .byTruncatingTail
        bar.addSubview(hint)
        var bx: CGFloat = 12
        for (t, a) in [("Rotate Left", #selector(rotateLeft(_:))), ("Rotate Right", #selector(rotateRight(_:))),
                       ("Center Crop", #selector(centerCrop(_:))), ("Reset", #selector(resetCrop(_:)))] {
            let b = NSButton(title: t, target: self, action: a)
            b.bezelStyle = .rounded
            b.frame = NSRect(x: bx, y: -2, width: 112, height: 30)
            bar.addSubview(b)
            bx += 114
        }
        for (b, a) in [(fitButton, #selector(fitInFrame(_:))), (fillButton, #selector(fillFrame(_:)))] {
            b.target = self
            b.action = a
            b.bezelStyle = .rounded
            b.frame = NSRect(x: bx, y: -2, width: 112, height: 30)
            bar.addSubview(b)
            bx += 114
        }
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: W - 230, y: -2, width: 104, height: 30)
        cancel.autoresizingMask = [.minXMargin]
        let ok = NSButton(title: "OK", target: self, action: #selector(commit(_:)))
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        ok.frame = NSRect(x: W - 118, y: -2, width: 104, height: 30)
        ok.autoresizingMask = [.minXMargin]
        bar.addSubview(cancel)
        bar.addSubview(ok)
        content.addSubview(bar)

        canvas.frame = NSRect(x: 0, y: 194, width: W, height: H - 194)
        canvas.autoresizingMask = [.width, .height]
        canvas.tool = self
        content.addSubview(canvas)
        w.setFrameAutosaveName("InstaBinderCrop")
        if !w.setFrameUsingName("InstaBinderCrop") { w.center() }
        window = w
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel(nil)
        return false
    }

    func choosePage(_ i: Int) {
        guard i >= 0, i < pages.count, i != current else { return }
        window?.makeFirstResponder(canvas)
        current = i
        active = 0
        reload()
    }

    func reload() {
        let single = isSingle
        for u in unitLabels.dropFirst() { u.stringValue = single ? "%" : "in" }
        fitButton.isHidden = single
        fillButton.isHidden = single
        for (i, f) in fields.enumerated() where i > 0 { f.isEnabled = !framesFixed; steppers[i].isEnabled = !framesFixed }
        sizeLock.isEnabled = !framesFixed
        posLock.isEnabled = !framesFixed
        let mods = " Round handles scale the picture (Cmd: always the picture). Shift: proportions / straight moves; Option: from the centre. Cmd-Z: undo."
        hint.stringValue = (single
            ? "Drag the box's edges or corners to size it, its middle to move it."
            : (framesFixed ? "A custom layout: its frames stay as the layout has them. Click a picture, drag it inside its frame."
                           : "Click a picture to work on it. Drag a frame's edges (the neighbour follows, keeping the gap) or the picture inside it.")) + mods
        hint.toolTip = hint.stringValue
        let what = page.images.count > 1 ? " (\(page.images.count) pictures)" : (page.images.first.map { " (" + IBNames.base($0) + ")" } ?? " (no pictures yet)")
        window?.title = "Crop \u{2014} page \(current + 1) of \(pages.count)" + what
        refreshFields()
        canvas.needsDisplay = true
        strip.needsDisplay = true
    }

    func refreshFields() {
        let v = values()
        for (i, f) in fields.enumerated() where f.currentEditor() == nil {
            f.stringValue = format(v[i], i == 0 ? 1 : (isSingle ? 1 : 3))
        }
    }

    private func format(_ v: Double, _ digits: Int) -> String {
        let p = pow(10, Double(digits))
        let r = (v * p).rounded() / p
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    // MARK: Undo (alpha.128)

    /// Before a change: the way back (and forward again).
    func remember(_ name: String) {
        let snap = (pages, turns, current, active)
        undo.registerUndo(withTarget: self) { me in me.restore(snap, name) }
        undo.setActionName(name)
    }

    private func restore(_ s: ([IBPage], [String: Int], Int, Int), _ name: String) {
        let now = (pages, turns, current, active)
        undo.registerUndo(withTarget: self) { me in me.restore(now, name) }
        undo.setActionName(name)
        pages = s.0
        turns = s.1
        current = min(max(0, s.2), max(0, pages.count - 1))
        active = s.3
        reload()
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { return undo }
    @objc func undo(_ sender: Any?) { if undo.canUndo { undo.undo() } }
    @objc func redo(_ sender: Any?) { if undo.canRedo { undo.redo() } }
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(undo(_:)) { item.title = undo.undoMenuItemTitle; return undo.canUndo }
        if item.action == #selector(redo(_:)) { item.title = undo.redoMenuItemTitle; return undo.canRedo }
        return true
    }

    // MARK: The picture's shape and turns

    func turn(_ path: String) -> Int { return ((turns[path] ?? 0) % 4 + 4) % 4 }

    /// width / height of the picture as turned.
    func shownAspect(_ path: String) -> CGFloat {
        let a = IBPictures.shared.aspect(path) ?? 1.5
        return turn(path) % 2 == 1 ? 1 / a : a
    }

    // MARK: One-picture page: box and scale

    var singleCrop: (box: CGRect, scale: CGFloat) {
        if case .single(let b, let k)? = page.crops[page.images[0]] { return (b, k) }
        return (CGRect(x: 0, y: 0, width: 1, height: 1), 1)
    }

    func setSingle(_ box: CGRect, _ scale: CGFloat) {
        var b = box
        b.size.width = max(0.02, b.width)
        b.size.height = max(0.02, b.height)
        let k = min(10, max(0.1, scale))
        let path = page.images[0]
        let plain = abs(b.minX) < 0.0005 && abs(b.minY) < 0.0005 && abs(b.width - 1) < 0.0005 && abs(b.height - 1) < 0.0005 && abs(k - 1) < 0.0005
        pages[current].crops[path] = plain ? nil : .single(box: b, scale: k)
    }

    // MARK: Multi-picture page: frames and pictures (page points)

    var geo: IBPageGeo {
        let t = turns
        return IBGeometry.page(page, settings: settings, aspect: { IBPictures.shared.aspect($0) }, turns: { t[$0] ?? 0 })
    }

    func setMulti(_ i: Int, frame: CGRect, image: CGRect) {
        guard i >= 0, i < page.images.count else { return }
        pages[current].crops[page.images[i]] = .multi(frame: frame, image: image)
    }

    /// The picture filling (or fitting) a frame, centred.
    func placed(_ i: Int, in frame: CGRect, fill: Bool) -> CGRect {
        return IBGeometry.place(shownAspect(page.images[i]), in: frame, fill: fill)
    }

    // MARK: Fields

    func values() -> [Double] {
        if isSingle {
            let c = singleCrop
            return [Double(c.scale) * 100, Double(c.box.width) * 100, Double(c.box.height) * 100, Double(c.box.minX) * 100, Double(c.box.minY) * 100]
        }
        let g = geo
        guard active < g.slots.count else { return [100, 0, 0, 0, 0] }
        let s = g.slots[active]
        let fill = placed(active, in: s.frame, fill: true)
        return [Double(s.image.width / max(fill.width, 0.001)) * 100, Double(s.frame.width) / 72, Double(s.frame.height) / 72,
                Double(s.frame.minX) / 72, Double(s.frame.minY) / 72]
    }

    func apply(_ tag: Int, _ v: Double) {
        if framesFixed && tag > 0 { return }
        if isSingle {
            var (b, k) = singleCrop
            switch tag {
            case 0: k = CGFloat(v / 100)
            case 1: b.size.width = CGFloat(v / 100)
            case 2: b.size.height = CGFloat(v / 100)
            case 3: b.origin.x = CGFloat(v / 100)
            default: b.origin.y = CGFloat(v / 100)
            }
            setSingle(b, k)
        } else {
            let g = geo
            guard active < g.slots.count else { return }
            var f = g.slots[active].frame, im = g.slots[active].image
            switch tag {
            case 0:
                let fill = placed(active, in: f, fill: true)
                let want = max(0.05, CGFloat(v / 100)) * fill.width
                let k = want / max(im.width, 0.001)
                im = CGRect(x: f.midX + (im.minX - f.midX) * k, y: f.midY + (im.minY - f.midY) * k, width: im.width * k, height: im.height * k)
            case 1: f.size.width = max(18, CGFloat(v * 72))
            case 2: f.size.height = max(18, CGFloat(v * 72))
            case 3: f.origin.x = CGFloat(v * 72)
            default: f.origin.y = CGFloat(v * 72)
            }
            setMulti(active, frame: f, image: im)
        }
        canvas.needsDisplay = true
        strip.needsDisplay = true
        refreshFields()
    }

    func step(_ tag: Int, _ dir: Int, coarse: Bool) {
        let fine: Double = tag == 0 ? 1 : (isSingle ? 0.1 : 0.01)
        applyLinked(tag, values()[tag] + Double(dir) * fine * (coarse ? 10 : 1))
    }

    private static let fieldNames = ["Picture Size", "Width", "Height", "X", "Y"]

    /// A field's new value; with the padlock closed its partner follows (W and H in proportion, X and Y by the
    /// same amount). One Undo step.
    func applyLinked(_ tag: Int, _ v: Double) {
        let cur = values()
        guard tag >= 0, tag < cur.count, abs(cur[tag] - v) > 0.00001 else { refreshFields(); return }
        remember("Change " + IBCropTool.fieldNames[tag])
        apply(tag, v)
        if (tag == 1 || tag == 2) && sizeLock.state == .on && abs(cur[tag]) > 0.00001 {
            let other = tag == 1 ? 2 : 1
            apply(other, cur[other] * v / cur[tag])
        } else if (tag == 3 || tag == 4) && posLock.state == .on {
            let other = tag == 3 ? 4 : 3
            apply(other, cur[other] + (v - cur[tag]))
        }
    }

    @objc private func fieldChanged(_ sender: NSTextField) {
        guard let v = Double(sender.stringValue.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "%", with: "")) else { refreshFields(); return }
        applyLinked(sender.tag, v)
    }

    @objc private func stepped(_ sender: NSStepper) {
        let dir = sender.integerValue > 0 ? 1 : -1
        sender.integerValue = 0
        step(sender.tag, dir, coarse: NSEvent.modifierFlags.contains(.shift))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let up = sel == #selector(NSResponder.moveUp(_:)), down = sel == #selector(NSResponder.moveDown(_:))
        let upS = sel == #selector(NSResponder.moveUpAndModifySelection(_:)), downS = sel == #selector(NSResponder.moveDownAndModifySelection(_:))
        guard up || down || upS || downS else { return false }
        if let v = Double(textView.string.replacingOccurrences(of: ",", with: ".")), abs(v - values()[control.tag]) > 0.0001 { applyLinked(control.tag, v) }
        step(control.tag, (up || upS) ? 1 : -1, coarse: upS || downS)
        textView.string = format(values()[control.tag], control.tag == 0 ? 1 : (isSingle ? 1 : 3))
        return true
    }

    // MARK: Buttons

    private func rotate(_ dir: Int) {
        if page.images.isEmpty { return }
        remember(dir < 0 ? "Rotate Left" : "Rotate Right")
        let path = isSingle ? page.images[0] : (active < page.images.count ? page.images[active] : page.images[0])
        let frame = isSingle ? nil : (active < geo.slots.count ? geo.slots[active].frame : nil)
        turns[path] = ((turn(path) + dir) % 4 + 4) % 4
        if turns[path] == 0 { turns.removeValue(forKey: path) }
        if isSingle {
            pages[current].crops.removeValue(forKey: path)
        } else if let f = frame, pages[current].crops[path] != nil {
            setMulti(active, frame: f, image: placed(active, in: f, fill: true))
        }
        reload()
    }

    @objc private func rotateLeft(_ s: Any?) { rotate(-1) }
    @objc private func rotateRight(_ s: Any?) { rotate(1) }

    @objc private func centerCrop(_ s: Any?) {
        remember("Center Crop")
        if isSingle {
            let (b, k) = singleCrop
            setSingle(CGRect(x: (1 - b.width) / 2, y: (1 - b.height) / 2, width: b.width, height: b.height), k)
        } else {
            let g = geo
            guard active < g.slots.count else { return }
            let f = g.slots[active].frame, im = g.slots[active].image
            setMulti(active, frame: f, image: CGRect(x: f.midX - im.width / 2, y: f.midY - im.height / 2, width: im.width, height: im.height))
        }
        reload()
    }

    @objc private func resetCrop(_ s: Any?) {
        remember("Reset")
        pages[current].crops = [:]
        reload()
    }

    @objc private func fitInFrame(_ s: Any?) {
        let g = geo
        guard !isSingle, active < g.slots.count else { return }
        remember("Fit in Frame")
        let im = placed(active, in: g.slots[active].frame, fill: false)
        setMulti(active, frame: im, image: im)
        reload()
    }

    @objc private func fillFrame(_ s: Any?) {
        let g = geo
        guard !isSingle, active < g.slots.count else { return }
        remember("Fill Frame")
        let f = g.slots[active].frame
        setMulti(active, frame: f, image: placed(active, in: f, fill: true))
        reload()
    }

    @objc private func cancel(_ s: Any?) {
        undo.removeAllActions()
        window?.orderOut(nil)
        pages = []
        onCommit = nil
    }

    @objc private func commit(_ s: Any?) {
        window?.makeFirstResponder(canvas)
        let changed = !(pages == original.pages && turns == original.turns)
        let done = onCommit
        let ps = pages, ts = turns
        window?.orderOut(nil)
        onCommit = nil
        pages = []
        undo.removeAllActions()
        if changed { done?(ps, ts) }
    }
}

// MARK: - The canvas

final class IBCropCanvas: NSView {
    weak var tool: IBCropTool?
    private enum Grab { case none, move, edges(left: Bool, right: Bool, top: Bool, bottom: Bool), image, scale(hx: CGFloat, hy: CGFloat) }
    private var grab = Grab.none
    private var recorded = false          // this drag's Undo step is registered
    private var last = NSPoint.zero
    private var startSingle: (box: CGRect, scale: CGFloat)?
    private var startGeo: IBPageGeo?
    private var startPoint = NSPoint.zero

    override var isFlipped: Bool { return true }
    override var acceptsFirstResponder: Bool { return true }

    // One-picture page: the picture at 100 % (D), as scaled (Ds), the box.
    private func singleRects(_ t: IBCropTool) -> (d: CGRect, ds: CGRect, box: CGRect) {
        let area = bounds.insetBy(dx: 40, dy: 30)
        let d = IBGeometry.place(t.shownAspect(t.page.images[0]), in: area, fill: false)
        let c = t.singleCrop
        let k = c.scale
        let ds = CGRect(x: d.midX - d.width * k / 2, y: d.midY - d.height * k / 2, width: d.width * k, height: d.height * k)
        let b = CGRect(x: d.minX + c.box.minX * d.width, y: d.minY + c.box.minY * d.height, width: c.box.width * d.width, height: c.box.height * d.height)
        return (d, ds, b)
    }

    // Multi-picture page: the page's rectangle on the canvas and points -> canvas.
    private var pageRect: CGRect {
        let area = bounds.insetBy(dx: 30, dy: 24)
        return IBGeometry.place(792.0 / 612.0, in: area, fill: false)
    }
    private var k: CGFloat { return pageRect.width / 792 }
    private func toCanvas(_ r: CGRect) -> CGRect {
        let p = pageRect, kk = k
        return CGRect(x: p.minX + r.minX * kk, y: p.minY + r.minY * kk, width: r.width * kk, height: r.height * kk)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.16, alpha: 1).setFill()
        bounds.fill()
        guard let t = tool, !t.pages.isEmpty else { return }
        let accent = PluginKit.shared.color("accent", NSColor.keyboardFocusIndicatorColor)
        if t.isSingle {
            let r = singleRects(t)
            let path = t.page.images[0]
            if let img = IBRender.usable(IBPictures.shared.image(path, large: true)) {
                IBRender.drawImage(img, in: r.ds, quarters: t.turn(path))
            } else {
                NSColor(white: 0.4, alpha: 1).setFill()
                r.ds.fill()
            }
            let dim = NSBezierPath(rect: bounds)
            dim.append(NSBezierPath(rect: r.box))
            dim.windingRule = .evenOdd
            NSColor(white: 0, alpha: 0.55).setFill()
            dim.fill()
            NSColor.white.setStroke()
            let b = NSBezierPath(rect: r.box.insetBy(dx: -0.5, dy: -0.5))
            b.lineWidth = 1.5
            b.stroke()
            drawImageHandles(r.ds)
            drawHandles(r.box, NSColor.white)
            return
        }
        let pr = pageRect
        NSColor.white.setFill()
        pr.fill()
        let g = t.geo
        for (i, s) in g.slots.enumerated() where i < t.page.images.count {
            let path = t.page.images[i]
            let img = IBRender.usable(IBPictures.shared.image(path, large: true))
            let f = toCanvas(s.frame), im = toCanvas(s.image)
            if i == t.active, let im2 = img {
                IBRender.drawImage(im2, in: im, quarters: s.quarters, alpha: 0.3)     // what the frame leaves out
            }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: f).addClip()
            NSColor(white: 0.85, alpha: 1).setFill()
            f.fill()
            if let i2 = img { IBRender.drawImage(i2, in: im, quarters: s.quarters) }
            if i != t.active { NSColor(white: 1, alpha: 0.5).setFill(); f.fill() }
            NSGraphicsContext.restoreGraphicsState()
        }
        for (i, s) in g.slots.enumerated() where i < t.page.images.count {
            let f = toCanvas(s.frame)
            (i == t.active ? accent : NSColor(white: 0.5, alpha: 1)).setStroke()
            let b = NSBezierPath(rect: f.insetBy(dx: -0.5, dy: -0.5))
            b.lineWidth = i == t.active ? 2 : 1
            b.stroke()
            if i == t.active {
                drawImageHandles(toCanvas(s.image))
                if !t.framesFixed { drawHandles(f, accent) }
            }
        }
    }

    /// The picture's own handles (round): dragging one scales the picture under the crop (alpha.128).
    private func drawImageHandles(_ r: CGRect) {
        NSColor(white: 1, alpha: 0.45).setStroke()
        let e = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
        e.lineWidth = 1
        e.setLineDash([4, 3], count: 2, phase: 0)
        e.stroke()
        for (hx, hy) in IBCropCanvas.handleSpots {
            let c = NSPoint(x: r.minX + hx * r.width, y: r.minY + hy * r.height)
            let o = NSBezierPath(ovalIn: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill(); o.fill()
            NSColor(white: 0.15, alpha: 1).setStroke(); o.lineWidth = 1; o.stroke()
        }
    }

    private static let handleSpots: [(CGFloat, CGFloat)] = [(0, 0), (0.5, 0), (1, 0), (0, 0.5), (1, 0.5), (0, 1), (0.5, 1), (1, 1)]

    /// A picture handle at `p`: not where a box / frame handle is (that one wins) unless Cmd is held.
    private func imageHandle(_ img: CGRect, box: CGRect?, _ p: NSPoint, cmd: Bool) -> (CGFloat, CGFloat)? {
        for (hx, hy) in IBCropCanvas.handleSpots {
            let c = NSPoint(x: img.minX + hx * img.width, y: img.minY + hy * img.height)
            guard hypot(p.x - c.x, p.y - c.y) <= 7 else { continue }
            if !cmd, let b = box {
                let near = IBCropCanvas.handleSpots.contains { s in hypot(c.x - (b.minX + s.0 * b.width), c.y - (b.minY + s.1 * b.height)) <= 9 }
                if near { continue }
            }
            return (hx, hy)
        }
        return nil
    }

    private func drawHandles(_ r: CGRect, _ c: NSColor) {
        c.setFill()
        for p in [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY),
                  NSPoint(x: r.midX, y: r.minY), NSPoint(x: r.midX, y: r.maxY), NSPoint(x: r.minX, y: r.midY), NSPoint(x: r.maxX, y: r.midY)] {
            NSRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8).fill()
        }
    }

    /// Which edges of `r` are within reach of `p`.
    private func edges(_ r: CGRect, _ p: NSPoint) -> (Bool, Bool, Bool, Bool)? {
        let m: CGFloat = 7
        guard r.insetBy(dx: -m, dy: -m).contains(p) else { return nil }
        let l = abs(p.x - r.minX) <= m, ri = abs(p.x - r.maxX) <= m, t = abs(p.y - r.minY) <= m, b = abs(p.y - r.maxY) <= m
        return (l || ri || t || b) ? (l, ri && !l, t, b && !t) : nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let t = tool, !t.pages.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        startPoint = p
        last = p
        grab = .none
        recorded = false
        let cmd = event.modifierFlags.contains(.command)
        if t.isSingle {
            let r = singleRects(t)
            startSingle = t.singleCrop
            if let h = imageHandle(r.ds, box: r.box, p, cmd: cmd) { grab = .scale(hx: h.0, hy: h.1) }
            else if let e = edges(r.box, p) { grab = .edges(left: e.0, right: e.1, top: e.2, bottom: e.3) }
            else if r.box.contains(p) { grab = .move }
            return
        }
        let g = t.geo
        let activeFrame: CGRect? = !t.framesFixed && t.active < g.slots.count ? toCanvas(g.slots[t.active].frame) : nil
        if t.active < g.slots.count, let h = imageHandle(toCanvas(g.slots[t.active].image), box: activeFrame, p, cmd: cmd) {
            grab = .scale(hx: h.0, hy: h.1)
        } else if let af = activeFrame, let e = edges(af, p) {
            grab = .edges(left: e.0, right: e.1, top: e.2, bottom: e.3)
        } else if let i = g.slots.firstIndex(where: { toCanvas($0.frame).contains(p) }) {
            if i != t.active { t.active = i; t.refreshFields() }
            grab = .image
        }
        startGeo = t.geo
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let t = tool, !t.pages.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        let shift = event.modifierFlags.contains(.shift), alt = event.modifierFlags.contains(.option)
        if case .none = grab { return }
        if !recorded { recorded = true; t.remember("Crop") }
        if t.isSingle, let s0 = startSingle {
            let r = singleRects(t)
            var cdx = p.x - startPoint.x, cdy = p.y - startPoint.y
            if case .move = grab, shift { (cdx, cdy) = IBDrag.constrain(cdx, cdy) }
            let dx = cdx / r.d.width, dy = cdy / r.d.height
            var b = s0.box
            // the scaled picture's edges, in box units, for snapping (3 px)
            let ix0 = (r.ds.minX - r.d.minX) / r.d.width, ix1 = (r.ds.maxX - r.d.minX) / r.d.width
            let iy0 = (r.ds.minY - r.d.minY) / r.d.height, iy1 = (r.ds.maxY - r.d.minY) / r.d.height
            let sx = 3 / r.d.width, sy = 3 / r.d.height
            func snap(_ v: CGFloat, _ a: CGFloat, _ b2: CGFloat, _ tol: CGFloat) -> CGFloat {
                if abs(v - a) <= tol { return a }
                if abs(v - b2) <= tol { return b2 }
                return v
            }
            switch grab {
            case .move:
                b.origin.x += dx; b.origin.y += dy
                let nx = snap(b.minX, ix0, ix1 - b.width, sx), ny = snap(b.minY, iy0, iy1 - b.height, sy)
                b.origin = CGPoint(x: nx, y: ny)
            case .edges(left: let l, right: let ri, top: let tp, bottom: let bt) where shift || alt:
                // Shift: the box keeps its proportions; Option: it grows / shrinks around its centre
                let d = r.d
                let c0 = CGRect(x: d.minX + s0.box.minX * d.width, y: d.minY + s0.box.minY * d.height, width: s0.box.width * d.width, height: s0.box.height * d.height)
                let c1 = IBDrag.resize(c0, l: l, r: ri, t: tp, b: bt, dx: cdx, dy: cdy, keep: shift, center: alt, minW: 6, minH: 6)
                b = CGRect(x: (c1.minX - d.minX) / d.width, y: (c1.minY - d.minY) / d.height, width: c1.width / d.width, height: c1.height / d.height)
            case .edges(left: let l, right: let ri, top: let tp, bottom: let bt):
                var x0 = b.minX, x1 = b.maxX, y0 = b.minY, y1 = b.maxY
                if l { x0 = min(snap(x0 + dx, ix0, ix1, sx), x1 - 0.02) }
                if ri { x1 = max(snap(x1 + dx, ix0, ix1, sx), x0 + 0.02) }
                if tp { y0 = min(snap(y0 + dy, iy0, iy1, sy), y1 - 0.02) }
                if bt { y1 = max(snap(y1 + dy, iy0, iy1, sy), y0 + 0.02) }
                b = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            case .scale(hx: let hx, hy: let hy):
                // the picture scaled under the box: its opposite corner / side stays where it is on the picture
                // (Option: its centre); the box keeps its size
                let ds0 = CGRect(x: r.d.midX - r.d.width * s0.scale / 2, y: r.d.midY - r.d.height * s0.scale / 2,
                                 width: r.d.width * s0.scale, height: r.d.height * s0.scale)
                let ax: CGFloat = alt ? 0.5 : (hx == 0.5 ? 0.5 : 1 - hx), ay: CGFloat = alt ? 0.5 : (hy == 0.5 ? 0.5 : 1 - hy)
                let a = CGPoint(x: ds0.minX + ax * ds0.width, y: ds0.minY + ay * ds0.height)
                let h0 = CGPoint(x: ds0.minX + hx * ds0.width, y: ds0.minY + hy * ds0.height)
                let f = min(10 / s0.scale, max(0.1 / s0.scale, IBDrag.scaleFactor(anchor: a, handle: h0, to: p, hx: hx, hy: hy)))
                let k1 = s0.scale * f
                let r0 = IBCrop.region(box: s0.box, scale: s0.scale)
                let r1 = CGRect(x: ax + (r0.minX - ax) / f, y: ay + (r0.minY - ay) / f, width: r0.width / f, height: r0.height / f)
                t.setSingle(CGRect(x: 0.5 + (r1.minX - 0.5) * k1, y: 0.5 + (r1.minY - 0.5) * k1, width: r1.width * k1, height: r1.height * k1), k1)
                t.refreshFields()
                needsDisplay = true
                t.redraw()
                return
            default: return
            }
            t.setSingle(b, s0.scale)
            t.refreshFields()
            needsDisplay = true
            t.redraw()
            return
        }
        guard let g0 = startGeo, t.active < g0.slots.count else { return }
        let kk = k
        var dx = (p.x - startPoint.x) / kk, dy = (p.y - startPoint.y) / kk
        let tol = 3 / kk
        let s0 = g0.slots[t.active]
        switch grab {
        case .image:
            if shift { (dx, dy) = IBDrag.constrain(dx, dy) }
            var im = s0.image.offsetBy(dx: dx, dy: dy)
            let f = s0.frame
            if abs(im.minX - f.minX) <= tol { im.origin.x = f.minX } else if abs(im.maxX - f.maxX) <= tol { im.origin.x = f.maxX - im.width }
            if abs(im.minY - f.minY) <= tol { im.origin.y = f.minY } else if abs(im.maxY - f.maxY) <= tol { im.origin.y = f.maxY - im.height }
            t.setMulti(t.active, frame: f, image: im)
        case .edges(left: let l, right: let ri, top: let tp, bottom: let bt):
            moveEdges(t, g0, l: l, r: ri, top: tp, bottom: bt, dx: dx, dy: dy, tol: tol, keep: shift, center: alt)
        case .scale(hx: let hx, hy: let hy):
            let im0 = s0.image
            let ax: CGFloat = alt ? 0.5 : (hx == 0.5 ? 0.5 : 1 - hx), ay: CGFloat = alt ? 0.5 : (hy == 0.5 ? 0.5 : 1 - hy)
            let a = CGPoint(x: im0.minX + ax * im0.width, y: im0.minY + ay * im0.height)
            let h0 = CGPoint(x: im0.minX + hx * im0.width, y: im0.minY + hy * im0.height)
            let f = max(0.05, IBDrag.scaleFactor(anchor: a, handle: h0, to: CGPoint(x: h0.x + dx, y: h0.y + dy), hx: hx, hy: hy))
            let im = CGRect(x: a.x + (im0.minX - a.x) * f, y: a.y + (im0.minY - a.y) * f, width: im0.width * f, height: im0.height * f)
            t.setMulti(t.active, frame: s0.frame, image: im)
        default: return
        }
        t.refreshFields()
        needsDisplay = true
        t.redraw()
    }

    /// A frame's edges moved; a neighbour whose facing edge is one gap away follows, keeping the gap. Edges
    /// snap to the default layout's edges.
    private func moveEdges(_ t: IBCropTool, _ g0: IBPageGeo, l l0: Bool, r r0: Bool, top top0: Bool, bottom bottom0: Bool, dx: CGFloat, dy: CGFloat, tol: CGFloat,
                           keep: Bool = false, center: Bool = false) {
        var l = l0, r = r0, top = top0, bottom = bottom0
        let gap = t.settings.gap
        let cells = IBGeometry.defaultCells(t.page, settings: t.settings)
        let xs = cells.flatMap { [$0.minX, $0.maxX] }, ys = cells.flatMap { [$0.minY, $0.maxY] }
        func snap(_ v: CGFloat, _ list: [CGFloat]) -> CGFloat {
            for c in list where abs(v - c) <= tol { return c }
            return v
        }
        let a = g0.slots[t.active].frame
        var x0 = a.minX, x1 = a.maxX, y0 = a.minY, y1 = a.maxY
        if keep || center {
            // Shift: proportions kept; Option: around the frame's centre (no snapping then)
            let nr = IBDrag.resize(a, l: l, r: r, t: top, b: bottom, dx: dx, dy: dy, keep: keep, center: center, minW: 18, minH: 18)
            x0 = nr.minX; x1 = nr.maxX; y0 = nr.minY; y1 = nr.maxY
            l = abs(x0 - a.minX) > 0.01; r = abs(x1 - a.maxX) > 0.01; top = abs(y0 - a.minY) > 0.01; bottom = abs(y1 - a.maxY) > 0.01
        } else {
            if l { x0 = min(snap(x0 + dx, xs), x1 - 18) }
            if r { x1 = max(snap(x1 + dx, xs), x0 + 18) }
            if top { y0 = min(snap(y0 + dy, ys), y1 - 18) }
            if bottom { y1 = max(snap(y1 + dy, ys), y0 + 18) }
        }
        let nf = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        t.setMulti(t.active, frame: nf, image: g0.slots[t.active].image)
        for (j, s) in g0.slots.enumerated() where j != t.active && j < t.page.images.count {
            var f = s.frame
            let overlapY = min(f.maxY, a.maxY) - max(f.minY, a.minY) > 1, overlapX = min(f.maxX, a.maxX) - max(f.minX, a.minX) > 1
            var moved = false
            if r && overlapY && abs(f.minX - (a.maxX + gap)) < 1 { let e = f.maxX; f.origin.x = x1 + gap; f.size.width = max(18, e - f.minX); moved = true }
            if l && overlapY && abs(f.maxX - (a.minX - gap)) < 1 { f.size.width = max(18, x0 - gap - f.minX); moved = true }
            if bottom && overlapX && abs(f.minY - (a.maxY + gap)) < 1 { let e = f.maxY; f.origin.y = y1 + gap; f.size.height = max(18, e - f.minY); moved = true }
            if top && overlapX && abs(f.maxY - (a.minY - gap)) < 1 { f.size.height = max(18, y0 - gap - f.minY); moved = true }
            if moved { t.setMulti(j, frame: f, image: s.image) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        grab = .none
        startSingle = nil
        startGeo = nil
    }

    override func keyDown(with event: NSEvent) {
        guard let t = tool, !t.pages.isEmpty, let u = event.charactersIgnoringModifiers?.unicodeScalars.first?.value else { super.keyDown(with: event); return }
        let coarse = event.modifierFlags.contains(.shift)
        var dx: CGFloat = 0, dy: CGFloat = 0
        switch u {
        case 0xF702: dx = -1
        case 0xF703: dx = 1
        case 0xF700: dy = -1
        case 0xF701: dy = 1
        default: super.keyDown(with: event); return
        }
        t.remember("Nudge")
        if t.isSingle {
            let (b, sc) = t.singleCrop
            let st: CGFloat = coarse ? 0.01 : 0.001
            t.setSingle(b.offsetBy(dx: dx * st, dy: dy * st), sc)
        } else {
            let g = t.geo
            guard t.active < g.slots.count else { return }
            let st: CGFloat = coarse ? 10 : 1
            t.setMulti(t.active, frame: g.slots[t.active].frame, image: g.slots[t.active].image.offsetBy(dx: dx * st, dy: dy * st))
        }
        t.refreshFields()
        needsDisplay = true
        t.redraw()
    }
}

// MARK: - The filmstrip

final class IBCropStrip: NSView {
    weak var tool: IBCropTool?
    override var isFlipped: Bool { return true }

    private func cell(_ i: Int) -> CGRect {
        let h = bounds.height - 16, w = h * 792 / 612
        return CGRect(x: 10 + CGFloat(i) * (w + 10), y: 8, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.1, alpha: 1).setFill()
        bounds.fill()
        guard let t = tool else { return }
        let accent = PluginKit.shared.color("accent", NSColor.keyboardFocusIndicatorColor)
        let empty = NSAttributedString(string: "")
        for (i, p) in t.pages.enumerated() {
            let r = cell(i)
            if r.minX > bounds.maxX { break }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: r).addClip()
            let tr = NSAffineTransform()
            tr.translateX(by: r.minX, yBy: r.minY)
            tr.scale(by: r.width / 792)
            tr.concat()
            IBRender.draw(p, settings: t.settings, caption: empty, turns: t.turns)
            NSGraphicsContext.restoreGraphicsState()
            if i == t.current {
                accent.setStroke()
                let b = NSBezierPath(rect: r.insetBy(dx: -3, dy: -3))
                b.lineWidth = 3
                b.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let t = tool else { return }
        for i in 0..<t.pages.count where cell(i).contains(p) { t.choosePage(i); return }
    }
}
