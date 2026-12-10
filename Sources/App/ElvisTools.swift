// ElvisTools.swift
// 1.0.0-alpha.139 (user, Decision Log 2026-12-08): the Elvis Tools, after Elvis Browser's right sidebar.
// alpha.143 (user): the tools belong to each Elvis pane (no more one panel docked in a window or floating): an
// Elvis pane has a skinny strip of icons along its right edge, beside its list or Contact Sheet; a click opens
// that tool beside it (the name shows on hover), open tools are stacked top to bottom, the x at the foot of the
// strip folds them away, the left edge drags wider. The tools follow their own pane's selection - so it is always
// clear which pane they are about. I (Edit Metadata) opens Metadata. Which tools are open and how wide they are
// is remembered for every Elvis pane. Tools: Metadata (alpha.143: a list with pinned fields), Relations,
// Print, Transfers. Next, in the user's order: Rushes, LTO restore queue.
// Nothing here changes anything in Elvis.

import AppKit

protocol ElvisTool: AnyObject {
    var view: NSView { get }
    /// The pane changed folder, or its selection changed (nil: no pane).
    func follow(_ pane: BrowserPane?)
}

enum ElvisTools {
    struct Kind { let id: String; let title: String; let symbol: String; let glyph: String; let tip: String }
    static let kinds = [
        Kind(id: "metadata", title: "Metadata", symbol: "info.circle", glyph: "\u{24D8}", tip: "Metadata: every Elvis field of the selected asset (right-click a field to pin it to the top)"),
        Kind(id: "relations", title: "Relations", symbol: "link", glyph: "\u{21C4}", tip: "Relations: the assets Elvis relates to the selected one"),
        Kind(id: "print", title: "Print", symbol: "printer", glyph: "\u{2399}", tip: "Print: contact sheets, layout prints and boards of the selection"),
        Kind(id: "transfers", title: "Transfers", symbol: "arrow.up.arrow.down", glyph: "\u{21C5}", tip: "Transfers: downloads from and uploads to Elvis, with their progress"),
        Kind(id: "lto", title: "LTO", symbol: "externaldrive", glyph: "\u{1F4FC}", tip: "LTO: restore archived assets from tape, and the restore list"),
    ]
    static var known: [String] { return kinds.map { $0.id } }

    enum Key {
        static let open = "elvis.tools.open"
        static let width = "elvis.tools.width"
        static let expanded = "elvis.tools.expanded"
    }

    static var openTools: [String] {
        get { return ElvisToolsState.parse(UserDefaults.standard.string(forKey: Key.open) ?? "metadata", known: known) }
        set { UserDefaults.standard.set(ElvisToolsState.encode(newValue, known: known), forKey: Key.open) }
    }
    static var width: CGFloat {
        get { return CGFloat(ElvisToolsState.clampWidth(UserDefaults.standard.double(forKey: Key.width))) }
        set { UserDefaults.standard.set(ElvisToolsState.clampWidth(Double(newValue)), forKey: Key.width) }
    }
    static var expanded: Bool {
        get { return UserDefaults.standard.bool(forKey: Key.expanded) }
        set { UserDefaults.standard.set(newValue, forKey: Key.expanded) }
    }

    /// I in an Elvis pane: its tools with `tool` open.
    static func open(_ tool: String?, for pane: BrowserPane) { pane.elvisSide?.open(tool) }
    /// Metadata > Elvis Tools: show or fold away the pane's tools.
    static func toggle(for pane: BrowserPane) { pane.elvisSide?.toggleExpanded() }
    static func selectionChanged(in pane: BrowserPane) { pane.elvisSide?.follow(now: false) }

    /// Transfers started from `pane`: shown in it if it is an Elvis pane, else in an Elvis pane of its window,
    /// else in a small window of their own.
    static func showTransfers(near pane: BrowserPane?) {
        if let p = pane, ElvisCatalog.isElvis(p.currentPath), let s = p.elvisSide { s.open("transfers"); return }
        if let other = pane?.host?.panes.first(where: { ElvisCatalog.isElvis($0.currentPath) && $0.elvisSide != nil }) {
            other.elvisSide?.open("transfers")
            return
        }
        TransfersWindow.show()
    }

    /// The Elvis assets (and collections) selected in `pane`; the first one.
    static func selected(in pane: BrowserPane?) -> (entries: [FileEntry], first: FileEntry?) {
        guard let p = pane else { return ([], nil) }
        let sel = p.list.selectedRowEntries().filter {
            ElvisCatalog.isElvis($0.path) && ElvisCatalog.shared.ref($0.path).map { $0.kind == .asset || $0.kind == .collection } == true
        }
        return (sel, sel.first)
    }
}

/// One Elvis pane's tools: the strip and, when unfolded, the open tools beside its list or Contact Sheet.
final class ElvisPaneTools: NSObject {
    let panel = ElvisToolsPanel()
    private weak var pane: BrowserPane?
    private let widthConstraint: NSLayoutConstraint
    private var tools: [String: ElvisTool] = [:]
    private var expanded = ElvisTools.expanded
    private var shown = false
    private var pendingFollow = false

    init(pane: BrowserPane, host: NSView, width: NSLayoutConstraint) {
        self.pane = pane
        widthConstraint = width
        super.init()
        host.addSubview(panel)
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.pinEdges(to: host)
        panel.onToggle = { [weak self] id in self?.toggleTool(id) }
        panel.onClose = { [weak self] in self?.setExpanded(false) }
        panel.onResize = { [weak self] w in
            ElvisTools.width = w - ElvisToolsPanel.stripWidth
            self?.applyWidth()
        }
        rebuild()
    }

    /// The pane went to (or left) Elvis.
    func apply(inElvis: Bool) {
        let was = shown
        shown = inElvis
        panel.isHidden = !inElvis
        applyWidth()
        if inElvis { follow(now: !was) }
    }

    private func applyWidth() {
        let w: CGFloat = shown ? (expanded ? ElvisToolsPanel.stripWidth + ElvisTools.width : ElvisToolsPanel.stripWidth) : 0
        if widthConstraint.constant != w { widthConstraint.constant = w }
        panel.setExpanded(expanded)
    }

    func open(_ tool: String?) {
        if let t = tool, !ElvisTools.openTools.contains(t) { ElvisTools.openTools = ElvisToolsState.toggled(ElvisTools.openTools, t, known: ElvisTools.known) }
        if ElvisTools.openTools.isEmpty { ElvisTools.openTools = ["metadata"] }
        rebuild()
        setExpanded(true)
        follow(now: true)
        if let t = tool { panel.reveal(t) }
    }

    func toggleExpanded() { if expanded { setExpanded(false) } else { open(nil) } }

    private func setExpanded(_ on: Bool) {
        expanded = on
        ElvisTools.expanded = on
        applyWidth()
        if on { rebuild(); follow(now: true) }
        Log.shared?.info("Elvis Tools " + (on ? "unfolded" : "folded away"))
    }

    private func toggleTool(_ id: String) {
        if !expanded {
            open(id)
            return
        }
        ElvisTools.openTools = ElvisToolsState.toggled(ElvisTools.openTools, id, known: ElvisTools.known)
        if ElvisTools.openTools.isEmpty { setExpanded(false); rebuild(); return }
        rebuild()
        follow(now: true)
    }

    private func tool(_ id: String) -> ElvisTool? {
        if let t = tools[id] { return t }
        let t: ElvisTool
        switch id {
        case "metadata": t = ElvisMetaTool()
        case "relations": t = ElvisRelationsTool()
        case "print": t = ElvisPrintTool()
        case "transfers": t = ElvisTransfersTool()
        case "lto": t = ElvisLTOTool()
        default: return nil
        }
        tools[id] = t
        return t
    }

    private func rebuild() {
        panel.setTools(ElvisTools.openTools.compactMap { id -> (ElvisTools.Kind, NSView)? in
            guard let k = ElvisTools.kinds.first(where: { $0.id == id }), let t = tool(id) else { return nil }
            return (k, t.view)
        })
    }

    /// Tell the open tools (only while unfolded); arrow keys through a sheet make many changes - the last counts.
    func follow(now: Bool) {
        guard shown, expanded else { return }
        if now { pendingFollow = false; deliver(); return }
        if pendingFollow { return }
        pendingFollow = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let s = self, s.pendingFollow else { return }
            s.pendingFollow = false
            s.deliver()
        }
    }

    private func deliver() {
        for id in ElvisTools.openTools { tools[id]?.follow(pane) }
    }
}

/// Transfers started where no Elvis pane is open: a small window of their own.
enum TransfersWindow {
    private static var window: NSWindow?
    private static var tool: ElvisTransfersTool?
    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 360), styleMask: [.titled, .closable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Elvis Transfers"
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("ElvisTransfersWindow")
            if w.frame.origin == .zero { w.center() }
            let t = ElvisTransfersTool()
            w.contentView = t.view
            tool = t
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - The panel: stacked tools on the left, the icon strip on the right

final class ElvisToolsPanel: FillView {
    static let minWidth = CGFloat(ElvisToolsState.minWidth)
    static let stripWidth: CGFloat = 34

    var onToggle: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onResize: ((CGFloat) -> Void)?

    private let strip = FillView()
    private let stack = NSSplitView()
    private let grip = ElvisToolsGrip()
    private let hint = NSTextField(labelWithString: "")
    private let empty = NSTextField(wrappingLabelWithString: "Click an icon on the right to open a tool.")
    private var buttons: [String: ElvisStripButton] = [:]
    private let closeButton = ElvisStripButton()
    private var boxes: [String: ElvisToolBox] = [:]
    private var expanded = true

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        let tm = ThemeManager.shared
        fillColor = tm.background
        strip.fillColor = tm.sidebar
        stack.isVertical = false
        stack.dividerStyle = .thin
        empty.alignment = .center
        empty.font = NSFont.systemFont(ofSize: 12)
        empty.textColor = tm.secondaryText
        for v in [stack, empty, strip, grip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        // the strip's line toward the tools, in Elvis's blue
        let line = ElvisLine()
        line.translatesAutoresizingMaskIntoConstraints = false
        strip.addSubview(line)
        var last: NSView? = nil
        for k in ElvisTools.kinds {
            let b = ElvisStripButton()
            b.configure(symbol: k.symbol, glyph: k.glyph, tip: k.tip)
            b.target = self
            b.action = #selector(toolClicked(_:))
            b.identifier = NSUserInterfaceItemIdentifier(k.id)
            b.onHover = { [weak self, weak b] on in self?.showHint(on ? k.title : nil, at: b) }
            strip.addSubview(b)
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                b.centerXAnchor.constraint(equalTo: strip.centerXAnchor, constant: 1),
                b.topAnchor.constraint(equalTo: last?.bottomAnchor ?? strip.topAnchor, constant: last == nil ? 8 : 4),
                b.widthAnchor.constraint(equalToConstant: 28), b.heightAnchor.constraint(equalToConstant: 28),
            ])
            buttons[k.id] = b
            last = b
        }
        closeButton.configure(symbol: "sidebar.right", glyph: "\u{00BB}", tip: "Fold the tools away (the icons stay)")
        closeButton.target = self
        closeButton.action = #selector(closeClicked(_:))
        closeButton.onHover = { [weak self] on in self?.showHint(on ? "Fold Away" : nil, at: self?.closeButton) }
        strip.addSubview(closeButton)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.isToggle = false
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.drawsBackground = true
        hint.isBordered = false
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 4
        hint.isHidden = true
        hint.translatesAutoresizingMaskIntoConstraints = true
        grip.onDrag = { [weak self] w in self?.onResize?(w) }
        grip.panelWidth = { [weak self] in self?.bounds.width ?? 0 }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: topAnchor),
            strip.bottomAnchor.constraint(equalTo: bottomAnchor),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor),
            strip.widthAnchor.constraint(equalToConstant: ElvisToolsPanel.stripWidth),
            line.leadingAnchor.constraint(equalTo: strip.leadingAnchor),
            line.topAnchor.constraint(equalTo: strip.topAnchor),
            line.bottomAnchor.constraint(equalTo: strip.bottomAnchor),
            line.widthAnchor.constraint(equalToConstant: 2),
            closeButton.bottomAnchor.constraint(equalTo: strip.bottomAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.trailingAnchor.constraint(equalTo: strip.leadingAnchor),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
            empty.trailingAnchor.constraint(equalTo: strip.leadingAnchor, constant: -20),
            grip.topAnchor.constraint(equalTo: topAnchor),
            grip.bottomAnchor.constraint(equalTo: bottomAnchor),
            grip.leadingAnchor.constraint(equalTo: leadingAnchor),
            grip.widthAnchor.constraint(equalToConstant: 5),
        ])
        NSLayoutConstraint.activate([
            closeButton.centerXAnchor.constraint(equalTo: strip.centerXAnchor, constant: 1),
            closeButton.widthAnchor.constraint(equalToConstant: 28), closeButton.heightAnchor.constraint(equalToConstant: 28),
        ])
        // Folded to the strip, the tools have no room: these give way then.
        for c in [stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
                  empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20)] {
            c.priority = NSLayoutConstraint.Priority(700)
            c.isActive = true
        }
    }

    /// Unfolded: the open tools beside the strip; folded: the strip only.
    func setExpanded(_ on: Bool) {
        expanded = on
        stack.isHidden = !on
        grip.isHidden = !on
        empty.isHidden = !on || !stack.arrangedSubviews.isEmpty
        closeButton.isHidden = !on
        if !on { for b in buttons.values { b.isOn = false } } else { refreshLit() }
    }

    private var openIDs = Set<String>()
    private func refreshLit() { for (id, b) in buttons { b.isOn = expanded && openIDs.contains(id) } }

    /// The open tools, top to bottom.
    func setTools(_ list: [(ElvisTools.Kind, NSView)]) {
        openIDs = Set(list.map { $0.0.id })
        refreshLit()
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        for (k, v) in list {
            let box = boxes[k.id] ?? ElvisToolBox(title: k.title)
            box.onClose = { [weak self] in self?.onToggle?(k.id) }
            box.setContent(v)
            boxes[k.id] = box
            stack.addArrangedSubview(box)
        }
        empty.isHidden = !expanded || !list.isEmpty
        layoutSubtreeIfNeeded()
        let n = stack.arrangedSubviews.count
        if n > 1 {
            let h = (stack.bounds.height - CGFloat(n - 1) * stack.dividerThickness) / CGFloat(n)
            for i in 0..<(n - 1) { stack.setPosition(h * CGFloat(i + 1) + stack.dividerThickness * CGFloat(i), ofDividerAt: i) }
        }
    }

    /// Make sure `id`'s tool is not squeezed shut.
    func reveal(_ id: String) {
        guard let box = boxes[id], box.superview === stack, box.frame.height < 120 else { return }
        setTools(stack.arrangedSubviews.compactMap { v -> (ElvisTools.Kind, NSView)? in
            guard let e = boxes.first(where: { $0.value === v }), let k = ElvisTools.kinds.first(where: { $0.id == e.key }),
                  let c = e.value.content else { return nil }
            return (k, c)
        })
    }

    /// The name beside an icon - drawn in the window above everything, so it shows when the tools are folded.
    private func showHint(_ text: String?, at b: NSView?) {
        guard let t = text, let b = b, let host = window?.contentView else { hint.isHidden = true; return }
        if hint.superview !== host { hint.removeFromSuperview(); host.addSubview(hint, positioned: .above, relativeTo: nil) }
        let tm = ThemeManager.shared
        hint.stringValue = " " + t + " "
        hint.textColor = tm.text
        hint.backgroundColor = tm.sidebar.blended(withFraction: 0.25, of: ElvisWatermark.blue) ?? tm.sidebar
        hint.sizeToFit()
        let r = host.convert(b.bounds, from: b)
        let size = NSSize(width: hint.frame.width + 4, height: max(20, hint.frame.height + 4))
        hint.frame = NSRect(x: r.minX - size.width - 4, y: r.midY - size.height / 2, width: size.width, height: size.height)
        hint.isHidden = false
    }

    @objc private func toolClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        onToggle?(id)
    }
    @objc private func closeClicked(_ sender: Any?) { hint.isHidden = true; onClose?() }
}

/// One open tool: a title bar with a close box over the tool.
final class ElvisToolBox: FillView {
    var onClose: (() -> Void)?
    private(set) var content: NSView?
    private let bar = FillView()

    init(title: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let tm = ThemeManager.shared
        bar.fillColor = tm.sidebar
        bar.bottomLine = tm.separator
        let label = NSTextField(labelWithString: title)
        label.font = tm.smallBoldFont
        label.textColor = tm.text
        let close = NSButton(title: "\u{00D7}", target: self, action: #selector(closeClicked(_:)))
        close.isBordered = false
        close.toolTip = "Close " + title
        close.attributedTitle = NSAttributedString(string: "\u{00D7}", attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: tm.secondaryText])
        for v in [label, close] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; bar.addSubview(v) }
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -6),
            close.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setContent(_ v: NSView) {
        if content === v { return }
        content?.removeFromSuperview()
        content = v
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: bar.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: leadingAnchor),
            v.trailingAnchor.constraint(equalTo: trailingAnchor),
            v.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @objc private func closeClicked(_ sender: Any?) { onClose?() }
}

/// An icon in the strip; lit when its tool is open; tells the panel when the mouse is over it.
final class ElvisStripButton: NSButton {
    var onHover: ((Bool) -> Void)?
    var isToggle = true
    var isOn = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    private var glyph = ""

    func configure(symbol: String, glyph g: String, tip: String) {
        isBordered = false
        title = ""
        toolTip = tip      // the name shows at once beside the strip; this fuller sentence comes with the usual tooltip
        glyph = g
        image = nil
        if #available(macOS 11.0, *), let i = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) {
            image = i
            imagePosition = .imageOnly
            imageScaling = .scaleProportionallyDown
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; onHover?(true) }
    override func mouseExited(with event: NSEvent) { hovering = false; onHover?(false) }

    override func draw(_ dirtyRect: NSRect) {
        let tm = ThemeManager.shared
        let r = bounds.insetBy(dx: 1, dy: 1)
        if isToggle && isOn {
            ElvisWatermark.blue.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        } else if hovering {
            tm.text.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        }
        let color = isToggle && isOn ? tm.text : tm.secondaryText
        if let img = image {
            let tinted = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
                img.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18))
        } else {
            let s = NSAttributedString(string: glyph, attributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: color])
            let z = s.size()
            s.draw(at: NSPoint(x: bounds.midX - z.width / 2, y: bounds.midY - z.height / 2))
        }
    }
}

/// The tools' left edge: drag it to make them wider or narrower.
final class ElvisToolsGrip: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var panelWidth: (() -> CGFloat)?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {
        guard let w = window else { return }
        let startX = event.locationInWindow.x
        let startW = panelWidth?() ?? 0
        while let e = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let wanted = startW + (startX - e.locationInWindow.x)
            onDrag?(max(ElvisToolsPanel.minWidth, min(CGFloat(ElvisToolsState.maxWidth), wanted)))
            if e.type == .leftMouseUp { return }
        }
    }
}

// MARK: - Relations (read-only)

final class ElvisRelationsTool: NSObject, ElvisTool, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let view: NSView = FillView()
    private weak var pane: BrowserPane?
    private var path: String?
    private var gen = 0
    private var rows: [FileEntry] = []
    private var thumbs: [String: NSImage] = [:]
    private var asked = Set<String>()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()

    override init() {
        super.init()
        let tm = ThemeManager.shared
        status.font = NSFont.systemFont(ofSize: 11)
        status.textColor = tm.secondaryText
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rel"))
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 46
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(reveal(_:))
        let menu = NSMenu()                       // alpha.146 (user): right-click
        menu.delegate = self
        table.menu = menu
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = table
        for v in [status, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func follow(_ p: BrowserPane?) {
        pane = p
        let got = ElvisTools.selected(in: p)
        guard let e = got.first, ElvisCatalog.shared.ref(e.path)?.kind == .asset else {
            path = nil
            set([], p.map { ElvisCatalog.isElvis($0.currentPath) } == true ? "Select an Elvis asset to see what it is related to." : "Select an asset in an Elvis pane.")
            return
        }
        if e.path == path { return }
        path = e.path
        gen += 1
        let my = gen
        set([], "Asking Elvis what \(e.name) is related to\u{2026}")
        Elvis.queue.async { [weak self] in
            let l = ElvisCatalog.shared.related(e.path)
            DispatchQueue.main.async {
                guard let s = self, s.gen == my else { return }
                s.set(l.entries.filter { !ElvisCatalog.isMoreEntry($0.path) }, e.name + ": " + l.status)
            }
        }
    }

    private func set(_ list: [FileEntry], _ text: String) {
        rows = list
        status.stringValue = text
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let tm = ThemeManager.shared
        let id = NSUserInterfaceItemIdentifier("relcell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ElvisRelationCell ?? ElvisRelationCell()
        cell.identifier = id
        let e = rows[row]
        let ref = ElvisCatalog.shared.ref(e.path)
        cell.name.stringValue = e.name + (ref?.archived == true ? "  \u{1F4FC}" : "")
        cell.name.textColor = tm.text
        cell.folder.stringValue = Paths.parent(ref?.elvisPath ?? "")
        cell.folder.textColor = tm.secondaryText
        if ref?.kind == .collection {          // alpha.146: the collection icon
            cell.picture.image = ElvisCollectionIcon.image(side: 80).map { NSImage(cgImage: $0, size: NSSize(width: 40, height: 40)) }
            return cell
        }
        cell.picture.image = thumbs[e.path]
        if thumbs[e.path] == nil && !asked.contains(e.path) {
            asked.insert(e.path)
            let p = e.path
            Elvis.queue.async { [weak self] in
                guard let d = ElvisPictures.data(p, maxPixels: 120).first, let img = NSImage(data: d) else { return }
                DispatchQueue.main.async {
                    guard let s = self else { return }
                    s.thumbs[p] = img
                    if s.thumbs.count > 400 { s.thumbs.removeAll(); s.asked.removeAll() }
                    if let i = s.rows.firstIndex(where: { $0.path == p }) { s.table.reloadData(forRowIndexes: IndexSet(integer: i), columnIndexes: IndexSet(integer: 0)) }
                }
            }
        }
        return cell
    }

    /// Double-click: show the related asset in its folder, in the pane the panel follows.
    @objc private func reveal(_ sender: Any?) {
        let r = table.clickedRow
        guard r >= 0, r < rows.count, let p = pane else { return }
        let e = rows[r]
        p.navigate(to: Paths.parent(e.path), select: [Paths.lastComponent(e.path)])
    }

    // alpha.146 (user): right-click - Open in New Window, Show in This Pane, Copy Name

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let r = table.clickedRow
        guard r >= 0, r < rows.count else { return }
        for (title, sel) in [("Open in New Window", #selector(openInNewWindow(_:))), ("Show in This Pane", #selector(reveal(_:))),
                             ("Copy Name", #selector(copyName(_:)))] {
            let i = menu.addItem(withTitle: title, action: sel, keyEquivalent: "")
            i.target = self
            i.representedObject = rows[r].path
        }
    }

    /// The related asset in a new window, in its folder, selected (a collection: opened).
    @objc private func openInNewWindow(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, let d = NSApp.delegate as? AppDelegate else { return }
        if ElvisCatalog.shared.ref(path)?.kind == .collection {
            _ = d.newWindow(path: path)
            return
        }
        let w = d.newWindow(path: Paths.parent(path))
        let name = Paths.lastComponent(path)
        DispatchQueue.main.async { w.focusedPane?.navigate(to: Paths.parent(path), select: [name]) }
    }

    @objc private func copyName(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, let e = rows.first(where: { $0.path == path }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(e.name, forType: .string)
    }
}

final class ElvisRelationCell: NSTableCellView {
    let picture = NSImageView()
    let name = NSTextField(labelWithString: "")
    let folder = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 46))
        picture.imageScaling = .scaleProportionallyUpOrDown
        name.font = NSFont.systemFont(ofSize: 12)
        name.lineBreakMode = .byTruncatingMiddle
        folder.font = NSFont.systemFont(ofSize: 10)
        folder.lineBreakMode = .byTruncatingHead
        for v in [picture, name, folder] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        for v in [name, folder] { v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            picture.centerYAnchor.constraint(equalTo: centerYAnchor),
            picture.widthAnchor.constraint(equalToConstant: 40), picture.heightAnchor.constraint(equalToConstant: 40),
            name.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 8),
            name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            name.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            folder.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            folder.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            folder.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

// MARK: - Print (the Print window, alpha.138, for the selection)

final class ElvisPrintTool: NSObject, ElvisTool {
    let view: NSView = FillView()
    private weak var pane: BrowserPane?
    private let label = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "Print\u{2026}", target: nil, action: nil)

    override init() {
        super.init()
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = ThemeManager.shared.secondaryText
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(printClicked(_:))
        button.keyEquivalent = ""
        for v in [label, button] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            button.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
            button.leadingAnchor.constraint(equalTo: label.leadingAnchor),
        ])
    }

    func follow(_ p: BrowserPane?) {
        pane = p
        let n = ElvisTools.selected(in: p).entries.filter { ElvisCatalog.shared.ref($0.path)?.kind == .asset }.count
        label.stringValue = (n == 0 ? "Select the pictures to print." : "\(n) picture\(n == 1 ? "" : "s") selected.")
            + " Contact sheets, layout prints and boards (File > Print\u{2026}, \u{2318}P), from Elvis's previews - never the originals."
        button.isEnabled = n > 0
    }

    @objc private func printClicked(_ sender: Any?) { pane?.printPictures(nil) }
}
