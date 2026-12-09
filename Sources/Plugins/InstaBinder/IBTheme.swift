// IBTheme.swift - alpha.125 (user: "the side bar and top bar still don't follow the app's style; inherit every
// aspect of it"). PhotoLab's theme on InstaBinder's window, as PhotoLab draws its own: bars and the tools pane in
// the theme's sidebar colour with a separator line, the grids in its background colour, text in its text
// colours and font (family and size), buttons as PhotoLab's flat text buttons, binders as PhotoLab's tab chips.
// Applied when the window is built and again whenever PhotoLab's theme changes (PluginKit.themeChanged).
// Colours that mean something (InDesign missing, export done / failed) are left alone.

import AppKit

enum IBTheme {
    static var k: PluginKit { return PluginKit.shared }
    static var sidebar: NSColor { return k.color("sidebar", k.isDark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.93, alpha: 1)) }
    static var background: NSColor { return k.color("background", k.isDark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.98, alpha: 1)) }
    static var text: NSColor { return k.color("text", .labelColor) }
    static var secondaryText: NSColor { return k.color("secondaryText", .secondaryLabelColor) }
    static var accent: NSColor { return k.color("accent", .controlAccentColorCompat) }
    static var separator: NSColor { return k.color("separator", NSColor(white: 0.5, alpha: 0.5)) }
    /// PhotoLab's font size (10...18; 13 = macOS's own).
    static var fontSize: CGFloat {
        if let n = k.theme["fontSize"] as? NSNumber { return CGFloat(max(10, min(18, n.doubleValue))) }
        if let d = k.theme["fontSize"] as? Double { return CGFloat(max(10, min(18, d))) }
        return 13
    }

    /// PhotoLab's font: its family (empty = the system font) at `size`, as ThemeManager.makeFont.
    static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        let family = k.theme["fontFamily"] as? String ?? ""
        if !family.isEmpty,
            let f = NSFontManager.shared.font(withFamily: family, traits: bold ? [.boldFontMask] : [], weight: bold ? 9 : 5, size: size) {
            return f
        }
        return bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
    }

    /// A size made for macOS's 13 pt, scaled to PhotoLab's font size.
    static func scaled(_ designed: CGFloat) -> CGFloat {
        return max(9, (designed * fontSize / 13).rounded())
    }

    // What each control had before the first theming, so a second theme change starts from the same place.
    private final class Orig {
        let size: CGFloat, bold: Bool, secondary: Bool
        init(size: CGFloat, bold: Bool, secondary: Bool) { self.size = size; self.bold = bold; self.secondary = secondary }
    }
    private static let orig = NSMapTable<NSView, Orig>.weakToStrongObjects()

    private static func original(_ v: NSView, font: NSFont?, color: NSColor?) -> Orig {
        if let o = orig.object(forKey: v) { return o }
        let f = font ?? NSFont.systemFont(ofSize: 13)
        let bold = NSFontManager.shared.traits(of: f).contains(.boldFontMask)
        let secondary = color == NSColor.secondaryLabelColor || color == NSColor.tertiaryLabelColor || color == NSColor.disabledControlTextColor
        let o = Orig(size: f.pointSize, bold: bold, secondary: secondary)
        orig.setObject(o, forKey: v)
        return o
    }

    /// Is this a colour the theme may replace (a plain text colour, not a signal)?
    private static func plain(_ c: NSColor?) -> Bool {
        guard let c = c else { return true }
        if [NSColor.labelColor, .secondaryLabelColor, .tertiaryLabelColor, .controlTextColor, .textColor,
            .disabledControlTextColor].contains(c) { return true }
        return themed.contains(where: { $0 == c })
    }
    /// The colours this file gave out last time (so they are recognised as plain on the next change).
    private static var themed: [NSColor] = []

    /// The theme on everything in `root` (not inside the page grids: they draw themselves). `onlyNew`: only
    /// controls made since the last time (the window refreshes often; a theme change does everything again).
    static func apply(to root: NSView, onlyNew: Bool = false) {
        walk(root, onlyNew)
        themed = [text, secondaryText]
    }

    private static func done(_ v: NSView) -> Bool { return orig.object(forKey: v) != nil }

    private static func walk(_ v: NSView, _ onlyNew: Bool) {
        if v is IBGridView { return }
        let skip: Bool
        if !onlyNew { skip = false }
        else if v is IBBar || v is IBTabStrip || v is NSScrollView { skip = true }   // only a theme change redraws these
        else if let b = v as? NSButton, !(v is NSPopUpButton) {
            // a title set again since (refreshTools) comes back plain: style it again
            skip = done(b) && (b.title.isEmpty || (b.attributedTitle.length > 0 && b.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) != nil))
        } else { skip = done(v) }
        if !skip { style(view: v) }
        for s in v.subviews { walk(s, onlyNew) }
    }

    private static func style(view v: NSView) {
        switch v {
        case let bar as IBBar:
            bar.needsDisplay = true
        case let t as IBTabStrip:
            t.needsDisplay = true
        case let s as NSScrollView:
            if s.documentView is IBGridView {
                s.backgroundColor = background
            } else if s.documentView is IBFlippedView {
                s.drawsBackground = true          // the tools pane
                s.backgroundColor = sidebar
            }
        case let tv as NSTextView:
            _ = original(tv, font: tv.font, color: nil)
            tv.backgroundColor = background
            tv.insertionPointColor = text
            if plain(tv.textColor) { tv.textColor = text }
        case let f as NSTextField:
            if f.isEditable || f.isBezeled {
                if plain(f.textColor) { f.textColor = text }
                let o = original(f, font: f.font, color: nil)
                f.font = font(scaled(o.size), bold: o.bold)
            } else {
                let o = original(f, font: f.font, color: f.textColor)
                if plain(f.textColor) { f.textColor = o.secondary ? secondaryText : text }
                f.font = font(scaled(o.size), bold: o.bold)
            }
        case let b as NSPopUpButton:
            let o = original(b, font: b.font, color: nil)
            b.font = font(scaled(o.size), bold: o.bold)
        case let b as NSButton where !(v is NSPopUpButton):
            style(b)
        default:
            break
        }
    }

    /// PhotoLab's buttons: push buttons (rounded) become flat text in the theme's font and text colour (as
    /// ThemedButton); check boxes and radio buttons keep their box, with the title in the theme's font and colour.
    static func style(_ b: NSButton) {
        let o = original(b, font: b.font, color: nil)
        let f = font(scaled(o.size), bold: o.bold)
        if b.isBordered && (b.bezelStyle == .rounded || b.bezelStyle == .texturedRounded) {
            b.isBordered = false
            (b.cell as? NSButtonCell)?.highlightsBy = [.contentsCellMask]
        }
        if b.title.isEmpty { b.font = f; return }
        let p = NSMutableParagraphStyle()
        p.alignment = b.alignment
        b.attributedTitle = NSAttributedString(string: b.title, attributes: [.font: f, .foregroundColor: b.isEnabled ? text : secondaryText, .paragraphStyle: p])
        b.font = f
    }
}

extension NSColor {
    /// The system accent where macOS has one (10.14+), else blue.
    static var controlAccentColorCompat: NSColor {
        if #available(macOS 10.14, *) { return .controlAccentColor }
        return .systemBlue
    }
}

/// A bar (top bar, status bar, the tools pane) in the theme's sidebar colour, with a separator line along one edge.
final class IBBar: NSView {
    enum Line { case none, top, bottom, left }
    var line: Line = .none { didSet { needsDisplay = true } }

    convenience init(frame: NSRect, line: Line) {
        self.init(frame: frame)
        self.line = line
    }

    override func draw(_ dirtyRect: NSRect) {
        IBTheme.sidebar.setFill()
        bounds.fill()
        IBTheme.separator.setFill()
        switch line {
        case .top: NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        case .bottom: NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        case .left: NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        case .none: break
        }
    }
}

/// The binders as PhotoLab's tab chips (PathAndTabBars.TabChip): a rounded box each, the front one filled with
/// the accent. Takes the few NSSegmentedControl calls InstaBinder used, so the rest of the window is unchanged.
final class IBTabStrip: NSView {
    weak var target: AnyObject?
    var action: Selector?
    /// alpha.135 (user): an X on each chip; clicking it sends `closeAction` with `closingSegment` set.
    var closeAction: Selector?
    private(set) var closingSegment = -1
    private var labels: [String] = []
    var selectedSegment = -1 { didSet { needsDisplay = true } }
    var segmentCount: Int {
        get { return labels.count }
        set {
            if newValue < labels.count { labels.removeLast(labels.count - newValue) }
            while labels.count < newValue { labels.append("") }
            needsDisplay = true
        }
    }
    func setLabel(_ s: String, forSegment i: Int) { if i >= 0 && i < labels.count { labels[i] = s; needsDisplay = true } }
    func setWidth(_ w: CGFloat, forSegment i: Int) {}

    /// The X of chip `i` (in the strip's coordinates), at the chip's right end.
    func closeRect(_ i: Int) -> NSRect {
        let rs = chipRects()
        guard i >= 0 && i < rs.count else { return .zero }
        let r = rs[i].insetBy(dx: 2, dy: 1)
        let side: CGFloat = min(16, r.height - 4)
        return NSRect(x: r.maxX - side - 4, y: r.midY - side / 2, width: side, height: side)
    }

    /// alpha.136 (user): each tab as wide as its whole name; only when they don't all fit (a narrower window, more
    /// tabs) do the widest shrink - all down to the same width - and their names are cut short.
    func chipRects() -> [NSRect] {
        guard !labels.isEmpty else { return [] }
        let f = IBTheme.font(IBTheme.fontSize, bold: true)
        let natural = labels.map { ceil(($0 as NSString).size(withAttributes: [.font: f]).width) + 8 + 30 + 4 }
        let ws = IBTabStrip.fit(natural, into: bounds.width, minimum: 70)
        var x: CGFloat = 0
        return ws.map { w in
            defer { x += w }
            return NSRect(x: x, y: 0, width: w, height: bounds.height)
        }
    }

    /// Widths that fit `room`: the natural ones when they fit; else the widest are cut down to one common width
    /// (never under `minimum`, and never past the room when the minimum allows it).
    static func fit(_ natural: [CGFloat], into room: CGFloat, minimum: CGFloat) -> [CGFloat] {
        let total = natural.reduce(0, +)
        if total <= room || natural.isEmpty { return natural }
        // the cap c with sum(min(w, c)) == room
        let sorted = natural.sorted()
        var left = room, n = CGFloat(sorted.count)
        var cap = room / n
        for w in sorted {
            if w <= left / n { left -= w; n -= 1; continue }
            cap = left / n
            break
        }
        cap = max(minimum, floor(cap))
        return natural.map { min($0, cap) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, rect) in chipRects().enumerated() {
            let r = rect.insetBy(dx: 2, dy: 1)
            let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            let active = i == selectedSegment
            if active {
                IBTheme.accent.withAlphaComponent(0.22).setFill()
                path.fill()
                IBTheme.accent.setStroke()
            } else {
                IBTheme.separator.setStroke()
            }
            path.lineWidth = 1
            path.stroke()
            let f = IBTheme.font(IBTheme.fontSize, bold: active)
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            p.lineBreakMode = .byTruncatingTail
            let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: active ? IBTheme.text : IBTheme.secondaryText, .paragraphStyle: p]
            let h = (labels[i] as NSString).size(withAttributes: a).height
            (labels[i] as NSString).draw(in: NSRect(x: r.minX + 8, y: r.midY - h / 2, width: r.width - 30, height: h), withAttributes: a)
            // the X
            let x = closeRect(i).insetBy(dx: 4, dy: 4)
            let cross = NSBezierPath()
            cross.move(to: NSPoint(x: x.minX, y: x.minY)); cross.line(to: NSPoint(x: x.maxX, y: x.maxY))
            cross.move(to: NSPoint(x: x.minX, y: x.maxY)); cross.line(to: NSPoint(x: x.maxX, y: x.minY))
            cross.lineWidth = 1.5
            cross.lineCapStyle = .round
            (active ? IBTheme.text : IBTheme.secondaryText).setStroke()
            cross.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        click(at: p)
    }

    /// A click at `p`: on a chip's X sends `closeAction`, elsewhere on a chip selects it (`action`).
    func click(at p: NSPoint) {
        guard let i = chipRects().firstIndex(where: { $0.contains(p) }) else { return }
        if let c = closeAction, closeRect(i).insetBy(dx: -3, dy: -3).contains(p) {
            closingSegment = i
            NSApp.sendAction(c, to: target, from: self)
            return
        }
        selectedSegment = i
        if let a = action { NSApp.sendAction(a, to: target, from: self) }
    }
}

/// alpha.135 (user: "they should have a graphic outline so they look like buttons"): a flat button in the theme's
/// font and text colour (IBTheme.style leaves it borderless) inside a rounded outline; filled with the accent while
/// pressed. `fittingWidth` is the width its title needs.
final class IBOutlineButton: NSButton {
    static func make(_ title: String, _ target: AnyObject?, _ action: Selector?) -> IBOutlineButton {
        let b = IBOutlineButton(frame: NSRect(x: 0, y: 0, width: 100, height: 26))
        b.title = title
        b.target = target
        b.action = action
        b.isBordered = false
        b.setButtonType(.momentaryPushIn)
        (b.cell as? NSButtonCell)?.highlightsBy = []
        b.font = IBTheme.font(IBTheme.scaled(13))
        return b
    }

    /// The width its title needs, with room for the outline.
    var fittingWidth: CGFloat {
        let t = attributedTitle.length > 0 ? attributedTitle.size().width
            : (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13)]).width
        return ceil(t) + 24
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        if isHighlighted {
            IBTheme.accent.withAlphaComponent(0.35).setFill()
            path.fill()
        } else {
            IBTheme.background.withAlphaComponent(0.6).setFill()
            path.fill()
        }
        (isEnabled ? IBTheme.text.withAlphaComponent(0.45) : IBTheme.separator).setStroke()
        path.lineWidth = 1
        path.stroke()
        super.draw(dirtyRect)
    }
}

/// alpha.135 (user: "I see no progress bar anywhere"): the export's progress, drawn by InstaBinder itself in the
/// theme's colours (a rounded track, the accent filling `fraction` of it, the text on top), so it shows the same on
/// every macOS and theme.
final class IBProgressView: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var text = "" { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let track = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
        IBTheme.background.setFill()
        track.fill()
        let f = CGFloat(max(0, min(1, fraction)))
        if f > 0 {
            NSGraphicsContext.saveGraphicsState()
            track.addClip()
            IBTheme.accent.setFill()
            NSRect(x: r.minX, y: r.minY, width: r.width * f, height: r.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        IBTheme.text.withAlphaComponent(0.45).setStroke()
        track.lineWidth = 1
        track.stroke()
        guard !text.isEmpty else { return }
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: IBTheme.text, .paragraphStyle: p]
        let h = (text as NSString).size(withAttributes: a).height
        (text as NSString).draw(in: NSRect(x: 6, y: (bounds.height - h) / 2, width: bounds.width - 12, height: h), withAttributes: a)
    }
}

/// alpha.135 (user): the top bar's buttons - in this order, right-aligned, each as wide as its title, `gap` apart;
/// Apply (when shown) goes first; the binders' tabs take the room to their left.
enum IBTopBar {
    static let titles = ["New Binder", "Live Binder", "Open Binder\u{2026}", "Close Binder"]
    static let gap: CGFloat = 6

    static func layout(_ buttons: [IBOutlineButton], in top: NSView, tabs: NSView) {
        let shown = buttons.filter { !$0.isHidden }
        let xs = IBProgress.rowFrames(widths: shown.map { $0.fittingWidth }, right: top.bounds.width - 10, gap: gap)
        let y = ((top.bounds.height - 26) / 2).rounded()
        for (b, r) in zip(shown, xs) { b.frame = NSRect(x: r.x, y: y, width: r.width, height: 26) }
        let left = (xs.first?.x ?? top.bounds.width) - 12
        tabs.frame = NSRect(x: 12, y: ((top.bounds.height - 24) / 2).rounded(), width: max(60, left - 12), height: 24)
    }
}
