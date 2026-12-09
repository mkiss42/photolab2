// ElvisTools.swift
// 1.0.0-alpha.139 (user, Decision Log 2026-12-08): the Elvis Tools panel, after Elvis Browser's right sidebar.
//   - one panel for the app; docked on the right of a window (between the panes and the inspector) or floating
//     in a window of its own (the button at the foot of the strip switches; the choice is remembered);
//   - a skinny strip of icons on its right edge, each with its name on hover; a click opens or shuts a tool;
//   - the open tools are stacked top to bottom in the strip's order, each with its own title bar and close box;
//   - it follows the pane in front (docked: the focused pane of its window; floating: of the front window).
// Edit Metadata (I) in an Elvis pane opens it with Metadata. Tools now: Metadata (was the Elvis Metadata window),
// Relations (read-only, relatedTo:), Print. Next, in the user's order: Rushes, LTO restore queue, Downloads.
// Nothing here changes anything in Elvis.

import AppKit

/// One tool in the panel.
protocol ElvisTool: AnyObject {
    var view: NSView { get }
    /// The pane the panel follows changed, or its selection did (nil: no window).
    func follow(_ pane: BrowserPane?)
}

final class ElvisTools: NSObject, NSWindowDelegate {
    static let shared = ElvisTools()

    struct Kind { let id: String; let title: String; let symbol: String; let glyph: String; let tip: String }
    static let kinds = [
        Kind(id: "metadata", title: "Metadata", symbol: "info.circle", glyph: "\u{24D8}", tip: "Metadata: every Elvis field of the selected asset"),
        Kind(id: "relations", title: "Relations", symbol: "link", glyph: "\u{21C4}", tip: "Relations: the assets Elvis relates to the selected one"),
        Kind(id: "print", title: "Print", symbol: "printer", glyph: "\u{2399}", tip: "Print: contact sheets, layout prints and boards of the selection"),
        Kind(id: "transfers", title: "Transfers", symbol: "arrow.up.arrow.down", glyph: "\u{21C5}", tip: "Transfers: downloads from and uploads to Elvis, with their progress"),
    ]
    static var known: [String] { return kinds.map { $0.id } }

    private enum Key {
        static let open = "elvis.tools.open"
        static let docked = "elvis.tools.docked"
        static let width = "elvis.tools.width"
    }

    private(set) var panel: ElvisToolsPanel?
    private weak var dockHost: BrowserWindowController?
    private var floating: NSWindow?
    private var tools: [String: ElvisTool] = [:]
    private weak var followed: BrowserPane?
    private var pendingFollow = false

    var docked: Bool {
        get { return UserDefaults.standard.object(forKey: Key.docked) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.docked) }
    }
    var openTools: [String] {
        get { return ElvisToolsState.parse(UserDefaults.standard.string(forKey: Key.open) ?? "metadata", known: ElvisTools.known) }
        set { UserDefaults.standard.set(ElvisToolsState.encode(newValue, known: ElvisTools.known), forKey: Key.open) }
    }
    var width: CGFloat {
        get { return CGFloat(ElvisToolsState.clampWidth(UserDefaults.standard.double(forKey: Key.width))) }
        set { UserDefaults.standard.set(ElvisToolsState.clampWidth(Double(newValue)), forKey: Key.width) }
    }

    var isShowing: Bool {
        if let w = floating, w.isVisible { return true }
        if let h = dockHost, h.window?.isVisible == true, h.elvisToolsWidth > 0, panel?.window === h.window { return true }
        return false
    }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(mainWindowChanged(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
    }

    // MARK: Showing

    /// Show the panel for `pane` with `tool` open (I in an Elvis pane: "metadata").
    func open(_ tool: String?, for pane: BrowserPane) {
        if let t = tool, !openTools.contains(t) { openTools = ElvisToolsState.toggled(openTools, t, known: ElvisTools.known) }
        if openTools.isEmpty { openTools = ["metadata"] }
        show(near: pane)
        followed = pane
        rebuild()
        refollow(now: true)
        if let t = tool { panel?.reveal(t) }
    }

    /// View > Elvis Tools: show or hide.
    func toggle(for pane: BrowserPane) {
        if isShowing { close() } else { open(nil, for: pane) }
    }

    private func makePanel() -> ElvisToolsPanel {
        if let p = panel { return p }
        let p = ElvisToolsPanel()
        p.onToggle = { [weak self] id in self?.toggleTool(id) }
        p.onDockToggle = { [weak self] in self?.switchDocking() }
        p.onClose = { [weak self] in self?.close() }
        p.onResize = { [weak self] w in
            guard let s = self, let h = s.dockHost else { return }
            h.setElvisToolsWidth(w)
            s.width = h.elvisToolsWidth
        }
        panel = p
        return p
    }

    private func show(near pane: BrowserPane) {
        let p = makePanel()
        if docked, let h = pane.host, h.canDockElvisTools {
            if let f = floating { f.contentView = NSView(); f.orderOut(nil) }
            if let old = dockHost, old !== h { old.dockElvisTools(nil, width: 0) }
            dockHost = h
            p.setDocked(true)
            h.dockElvisTools(p, width: width)
        } else {
            if let old = dockHost { old.dockElvisTools(nil, width: 0); dockHost = nil }
            let w = floating ?? makeWindow()
            p.removeFromSuperview()
            p.setDocked(false)
            w.contentView = p
            w.makeKeyAndOrderFront(nil)
        }
        Log.shared?.info("Elvis Tools shown (" + (dockHost != nil ? "docked" : "floating") + ")")
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 720), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Elvis Tools"
        w.minSize = NSSize(width: ElvisToolsPanel.minWidth, height: 300)
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("ElvisToolsWindow")
        if w.frame.origin == .zero { w.center() }
        w.delegate = self
        floating = w
        return w
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === floating else { return }
        Log.shared?.info("Elvis Tools closed")
    }

    func close() {
        if let h = dockHost { h.dockElvisTools(nil, width: 0); dockHost = nil }
        if let w = floating, w.isVisible { w.orderOut(nil) }
        Log.shared?.info("Elvis Tools closed")
    }

    private func switchDocking() {
        let pane = followed ?? frontPane()
        docked.toggle()
        guard let p = pane else { close(); return }
        if docked, p.host?.canDockElvisTools != true { docked = false; NSSound.beep() }
        show(near: p)
        refollow(now: true)
    }

    private func toggleTool(_ id: String) {
        openTools = ElvisToolsState.toggled(openTools, id, known: ElvisTools.known)
        rebuild()
        refollow(now: true)
    }

    private func tool(_ id: String) -> ElvisTool? {
        if let t = tools[id] { return t }
        let t: ElvisTool
        switch id {
        case "metadata": t = ElvisMetaTool()
        case "relations": t = ElvisRelationsTool()
        case "print": t = ElvisPrintTool()
        case "transfers": t = ElvisTransfersTool()
        default: return nil
        }
        tools[id] = t
        return t
    }

    private func rebuild() {
        guard let p = panel else { return }
        let open = openTools
        p.setTools(open.compactMap { id -> (ElvisTools.Kind, NSView)? in
            guard let k = ElvisTools.kinds.first(where: { $0.id == id }), let t = tool(id) else { return nil }
            return (k, t.view)
        })
    }

    // MARK: Following the pane in front

    private func frontPane() -> BrowserPane? {
        if let h = dockHost, isShowing { return h.focusedPane }
        for w in [NSApp.mainWindow, NSApp.keyWindow] {
            if let h = w?.windowController as? BrowserWindowController, let p = h.focusedPane { return p }
        }
        return followed
    }

    /// The pane's selection changed.
    func selectionChanged(in pane: BrowserPane) {
        guard isShowing, pane === frontPane() else { return }
        followed = pane
        refollow(now: false)
    }

    /// A pane became the focused one in its window.
    func paneFocused(_ pane: BrowserPane) {
        guard isShowing, pane === frontPane() else { return }
        followed = pane
        refollow(now: false)
    }

    @objc private func mainWindowChanged(_ n: Notification) {
        guard isShowing, dockHost == nil, let h = (n.object as? NSWindow)?.windowController as? BrowserWindowController,
              let p = h.focusedPane else { return }
        followed = p
        refollow(now: false)
    }

    /// Tell the open tools; arrow keys through a contact sheet make many changes, so wait a moment for the last.
    private func refollow(now: Bool) {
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
        let p = followed
        for id in openTools { tools[id]?.follow(p) }
    }

    /// The first Elvis asset (or collection) selected in `pane`, and how many are selected.
    static func selected(in pane: BrowserPane?) -> (entries: [FileEntry], first: FileEntry?) {
        guard let p = pane else { return ([], nil) }
        let sel = p.list.selectedRowEntries().filter {
            ElvisCatalog.isElvis($0.path) && ElvisCatalog.shared.ref($0.path).map { $0.kind == .asset || $0.kind == .collection } == true
        }
        return (sel, sel.first)
    }
}

// MARK: - The panel: stacked tools on the left, the icon strip on the right

final class ElvisToolsPanel: FillView {
    static let minWidth = CGFloat(ElvisToolsState.minWidth)
    static let stripWidth: CGFloat = 34

    var onToggle: ((String) -> Void)?
    var onDockToggle: (() -> Void)?
    var onClose: (() -> Void)?
    var onResize: ((CGFloat) -> Void)?

    private let strip = FillView()
    private let stack = NSSplitView()
    private let grip = ElvisToolsGrip()
    private let hint = NSTextField(labelWithString: "")
    private let empty = NSTextField(wrappingLabelWithString: "Click an icon on the right to open a tool.")
    private var buttons: [String: ElvisStripButton] = [:]
    private let dockButton = ElvisStripButton()
    private let closeButton = ElvisStripButton()
    private var boxes: [String: ElvisToolBox] = [:]
    private var docked = true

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
        dockButton.target = self
        dockButton.action = #selector(dockClicked(_:))
        dockButton.onHover = { [weak self] on in self?.showHint(on ? (self?.docked == true ? "Float" : "Dock") : nil, at: self?.dockButton) }
        closeButton.configure(symbol: "xmark", glyph: "\u{00D7}", tip: "Close Elvis Tools")
        closeButton.target = self
        closeButton.action = #selector(closeClicked(_:))
        closeButton.onHover = { [weak self] on in self?.showHint(on ? "Close" : nil, at: self?.closeButton) }
        for b in [dockButton, closeButton] {
            strip.addSubview(b)
            b.translatesAutoresizingMaskIntoConstraints = false
            b.isToggle = false
        }
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.drawsBackground = true
        hint.isBordered = false
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 4
        hint.isHidden = true
        hint.translatesAutoresizingMaskIntoConstraints = true
        addSubview(hint)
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
            dockButton.bottomAnchor.constraint(equalTo: closeButton.topAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            stack.trailingAnchor.constraint(equalTo: strip.leadingAnchor),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            empty.trailingAnchor.constraint(equalTo: strip.leadingAnchor, constant: -20),
            grip.topAnchor.constraint(equalTo: topAnchor),
            grip.bottomAnchor.constraint(equalTo: bottomAnchor),
            grip.leadingAnchor.constraint(equalTo: leadingAnchor),
            grip.widthAnchor.constraint(equalToConstant: 5),
        ])
        for b in [dockButton, closeButton] {
            NSLayoutConstraint.activate([
                b.centerXAnchor.constraint(equalTo: strip.centerXAnchor, constant: 1),
                b.widthAnchor.constraint(equalToConstant: 28), b.heightAnchor.constraint(equalToConstant: 28),
            ])
        }
        setDocked(true)
    }

    func setDocked(_ d: Bool) {
        docked = d
        grip.isHidden = !d
        dockButton.configure(symbol: d ? "rectangle.portrait.on.rectangle.portrait" : "sidebar.right",
                             glyph: d ? "\u{29C9}" : "\u{25E7}",
                             tip: d ? "Float: put Elvis Tools in a window of its own" : "Dock: put Elvis Tools on the right of the window")
    }

    /// The open tools, top to bottom.
    func setTools(_ list: [(ElvisTools.Kind, NSView)]) {
        let ids = Set(list.map { $0.0.id })
        for (id, b) in buttons { b.isOn = ids.contains(id) }
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        for (k, v) in list {
            let box = boxes[k.id] ?? ElvisToolBox(title: k.title)
            box.onClose = { [weak self] in self?.onToggle?(k.id) }
            box.setContent(v)
            boxes[k.id] = box
            stack.addArrangedSubview(box)
        }
        empty.isHidden = !list.isEmpty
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

    private func showHint(_ text: String?, at b: NSView?) {
        guard let t = text, let b = b else { hint.isHidden = true; return }
        let tm = ThemeManager.shared
        hint.stringValue = " " + t + " "
        hint.textColor = tm.text
        hint.backgroundColor = tm.sidebar.blended(withFraction: 0.25, of: ElvisWatermark.blue) ?? tm.sidebar
        hint.sizeToFit()
        let r = convert(b.bounds, from: b)
        let size = NSSize(width: hint.frame.width + 4, height: max(20, hint.frame.height + 4))
        hint.frame = NSRect(x: r.minX - size.width - 4, y: r.midY - size.height / 2, width: size.width, height: size.height)
        hint.isHidden = false
    }

    @objc private func toolClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        onToggle?(id)
    }
    @objc private func dockClicked(_ sender: Any?) { hint.isHidden = true; onDockToggle?() }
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

/// The docked panel's left edge: drag it to make the panel wider or narrower.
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

// MARK: - Metadata (was the Elvis Metadata window, alpha.138)

final class ElvisMetaTool: NSObject, ElvisTool, NSSearchFieldDelegate {
    let view: NSView = FillView()
    private weak var pane: BrowserPane?
    private var path: String?
    private var gen = 0
    private let header = NSTextField(wrappingLabelWithString: "")
    private let legend = NSTextField(wrappingLabelWithString: "")
    private let find = NSSearchField()
    private let emptyCheck = NSButton(checkboxWithTitle: "Show empty", target: nil, action: nil)
    private let textView = NSTextView()
    private var record: [String: Any] = [:]

    override init() {
        super.init()
        build()
    }

    private func build() {
        let tm = ThemeManager.shared
        header.font = NSFont.boldSystemFont(ofSize: 12)
        header.textColor = tm.text
        header.isSelectable = true
        header.maximumNumberOfLines = 2
        legend.font = NSFont.systemFont(ofSize: 10)
        legend.textColor = tm.secondaryText
        legend.stringValue = "Read-only for now.  * Elvis also writes it into the file  \u{00B7}  \u{1F512} not editable in Elvis"
        find.placeholderString = "Find a field or value"
        find.delegate = self
        find.target = self
        find.action = #selector(redraw(_:))
        find.sendsSearchStringImmediately = true
        find.controlSize = .small
        emptyCheck.target = self
        emptyCheck.action = #selector(redraw(_:))
        emptyCheck.controlSize = .small
        emptyCheck.state = UserDefaults.standard.bool(forKey: "elvis.meta.showEmpty") ? .on : .off
        emptyCheck.attributedTitle = NSAttributedString(string: "Show empty", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: tm.secondaryText])
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = textView
        for v in [header, legend, find, emptyCheck, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        find.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            legend.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            legend.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            legend.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            find.topAnchor.constraint(equalTo: legend.bottomAnchor, constant: 6),
            find.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            emptyCheck.centerYAnchor.constraint(equalTo: find.centerYAnchor),
            emptyCheck.leadingAnchor.constraint(equalTo: find.trailingAnchor, constant: 8),
            emptyCheck.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -8),
            find.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            find.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
            scroll.topAnchor.constraint(equalTo: find.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let wide = find.widthAnchor.constraint(equalToConstant: 240)
        wide.priority = .defaultLow
        wide.isActive = true
    }

    func controlTextDidChange(_ obj: Notification) { redraw(nil) }

    func follow(_ p: BrowserPane?) {
        pane = p
        load()
    }

    /// The selection's first Elvis asset, read in the background (Elvis remembers the last 2,000).
    private func load() {
        gen += 1
        let my = gen
        guard let p = pane else { path = nil; show("No window"); return }
        let got = ElvisTools.selected(in: p)
        guard let e = got.first else {
            path = nil
            show(ElvisCatalog.isElvis(p.currentPath) ? "Select an Elvis asset." : "Select an asset in an Elvis pane.")
            return
        }
        if e.path == path, !record.isEmpty { return }
        path = e.path
        let more = got.entries.count > 1 ? "  (\(got.entries.count) selected - the first)" : ""
        header.stringValue = e.name + more
        if let m = ElvisCatalog.shared.cachedRecord(e.path) { record = m; redraw(nil); return }
        textView.alphaValue = 0.4
        Elvis.queue.async { [weak self] in
            let r = ElvisCatalog.shared.record(e.path)
            DispatchQueue.main.async {
                guard let s = self, s.gen == my else { return }
                s.textView.alphaValue = 1
                if let m = r.metadata { s.record = m; s.redraw(nil) } else { s.show(r.error ?? "Elvis sent nothing for this asset.") }
            }
        }
    }

    private func show(_ note: String) {
        record = [:]
        if path == nil { header.stringValue = "Metadata" }
        textView.alphaValue = 1
        textView.textStorage?.setAttributedString(NSAttributedString(string: note, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: ThemeManager.shared.secondaryText]))
    }

    @objc private func redraw(_ sender: Any?) {
        UserDefaults.standard.set(emptyCheck.state == .on, forKey: "elvis.meta.showEmpty")
        guard let p = path, let r = ElvisCatalog.shared.ref(p), !record.isEmpty else { return }
        let tm = ThemeManager.shared
        let rows = ElvisCatalog.metaRows(record, fields: ElvisCatalog.shared.fields, showEmpty: emptyCheck.state == .on, find: find.stringValue)
        let out = NSMutableAttributedString()
        let small = NSFont.systemFont(ofSize: 11)
        let bold = NSFont.boldSystemFont(ofSize: 11)
        let para = NSMutableParagraphStyle()
        let tab: CGFloat = max(110, min(180, (textView.bounds.width - 20) * 0.42))
        para.tabStops = [NSTextTab(textAlignment: .left, location: tab)]
        para.headIndent = tab
        para.paragraphSpacing = 2
        func line(_ s: String, _ attrs: [NSAttributedString.Key: Any]) { out.append(NSAttributedString(string: s + "\n", attributes: attrs)) }
        var top = r.elvisPath + "\n"
        if !ElvisCatalog.shared.archivedField.isEmpty {
            top += r.archived ? "\u{1F4FC} Archived (on tape): fields marked * will not be editable until it is restored.\n" : "On disk (not archived).\n"
        }
        if !r.checkedOutBy.isEmpty { top += "\u{1F512} Checked out by \(r.checkedOutBy)\n" }
        line(top, [.font: small, .foregroundColor: tm.secondaryText])
        var current: String? = nil
        for row in rows {
            if row.category != current {
                current = row.category
                line((row.category.isEmpty ? "Other" : row.category), [.font: bold, .foregroundColor: tm.text])
            }
            let mark = (row.fileFields ? "* " : "") + (row.editable ? "" : "\u{1F512} ")
            line(mark + row.name + "\t" + row.value, [.font: small, .foregroundColor: row.value.isEmpty ? tm.secondaryText.withAlphaComponent(0.6) : tm.text,
                                                       .paragraphStyle: para])
        }
        if rows.isEmpty { line(find.stringValue.isEmpty ? "Elvis has no values for this asset." : "No field matches.", [.font: small, .foregroundColor: tm.secondaryText]) }
        textView.textStorage?.setAttributedString(out)
    }
}

// MARK: - Relations (read-only)

final class ElvisRelationsTool: NSObject, ElvisTool, NSTableViewDataSource, NSTableViewDelegate {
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
