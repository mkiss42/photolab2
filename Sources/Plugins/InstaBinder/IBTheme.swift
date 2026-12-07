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

    private static let maxChip: CGFloat = 220

    private func chipRects() -> [NSRect] {
        guard !labels.isEmpty else { return [] }
        let w = min(IBTabStrip.maxChip, bounds.width / CGFloat(labels.count))
        return labels.indices.map { NSRect(x: CGFloat($0) * w, y: 0, width: w, height: bounds.height) }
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
            (labels[i] as NSString).draw(in: NSRect(x: r.minX + 8, y: r.midY - h / 2, width: r.width - 16, height: h), withAttributes: a)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = chipRects().firstIndex(where: { $0.contains(p) }) else { return }
        selectedSegment = i
        if let a = action { NSApp.sendAction(a, to: target, from: self) }
    }
}
