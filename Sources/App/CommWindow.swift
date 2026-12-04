// CommWindow.swift  (PhotoLab, alpha.84: Comm)
// Window > Comm: the PhotoLabs of the lab network on the left (All first), the history on the right,
// a line to type and Send at the bottom. Clicking a Mac on the left picks who the next message goes to
// (All, or that Mac only); the history shows every message, each with who sent it or who it went to.
//
// Paths: dropped (from anywhere in PhotoLab or Finder) on the message line or the history, they wait
// above the line until Send (Return); dropped on a Mac or on All on the left, they go at once.
// A path in the history: click = a new window on it; right-click = new window / active pane / copy path;
// drag it by its handle onto any pane = that pane shows it (CommDrag: the pane goes there - no file is
// copied or moved). A folder is opened; a file's folder is opened with the file selected.

import AppKit

// MARK: - A path dragged out of Comm

enum CommDrag {
    /// Carries one path of this Mac ({path, dir}). Only PhotoLab's panes read it; no file URL is put on
    /// the pasteboard, so Finder and other apps never copy or move anything from such a drag.
    static let type = NSPasteboard.PasteboardType("com.smp.photolab.comm-path")

    /// The Comm path being dragged, if this drag is one (read from the pasteboard in memory).
    static func item(_ info: NSDraggingInfo) -> (path: String, isDir: Bool)? {
        return item(FileDrag.pasteboard(info))
    }

    static func item(_ pb: NSPasteboard) -> (path: String, isDir: Bool)? {
        guard pb.types?.contains(type) == true, let d = pb.propertyList(forType: type) as? [String: Any],
            let p = d["path"] as? String, p.hasPrefix("/") else { return nil }
        return (p, d["dir"] as? Bool ?? false)
    }

    /// Paths dropped on Comm: a Comm path, file URLs (a folder's URL ends with "/": no file is asked),
    /// or the older list of file names.
    static func paths(_ pb: NSPasteboard) -> [(path: String, isDir: Bool)] {
        if let c = item(pb) { return [c] }
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: opts) as? [URL]) ?? []
        if !urls.isEmpty { return urls.map { (path: $0.path, isDir: $0.hasDirectoryPath) } }
        if let names = pb.propertyList(forType: FileDrag.filenamesType) as? [String] {
            return names.filter { $0.hasPrefix("/") }.map { (path: $0, isDir: $0.hasSuffix("/")) }
        }
        return []
    }

    static var dropTypes: [NSPasteboard.PasteboardType] { return [type, .fileURL, FileDrag.filenamesType] }

    /// The pane to use for "Open in Active Pane": the focused pane of the front PhotoLab window.
    static func frontPane() -> BrowserPane? {
        for w in NSApp.orderedWindows where w.isVisible && !w.isMiniaturized {
            if let c = w.windowController as? BrowserWindowController { return c.focusedPane ?? c.panes.first }
        }
        return nil
    }

    static func openInNewWindow(_ path: String, isDir: Bool) {
        App.log.info("COMM a sent path opened in a new window")
        PhotoLabReveal.show(path, open: isDir)
    }

    static func openInActivePane(_ path: String, isDir: Bool) {
        guard let pane = frontPane() else { openInNewWindow(path, isDir: isDir); return }
        pane.goToShared(path, isDir: isDir)
    }
}

// MARK: - Theme colours (alpha.87)

/// A rounded box whose colours are worked out each time it is drawn, in its window's appearance and
/// from the current theme. (alpha.84 set them once as CGColors when the view was made, outside any
/// appearance: under the Graphite theme the boxes came out white under white text.)
class CommBox: NSView {
    var boxFill: () -> NSColor = { ThemeManager.shared.background } { didSet { needsDisplay = true } }
    var boxBorder: () -> NSColor? = { ThemeManager.shared.separator } { didSet { needsDisplay = true } }
    var radius: CGFloat = 6 { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { return true }

    override func updateLayer() {
        guard let l = layer else { return }
        l.cornerRadius = radius
        l.backgroundColor = boxFill().cgColor
        if let b = boxBorder() {
            l.borderColor = b.cgColor
            l.borderWidth = 1
        } else {
            l.borderWidth = 0
        }
    }
}

// MARK: - One path (in the history, or waiting to be sent)

final class CommChipView: CommBox, NSDraggingSource {
    let item: CommItem
    /// This Mac's path for it (nil: not on a share mounted here).
    let local: String?
    var onRemove: (() -> Void)?
    private var downAt: NSPoint?
    private var dragged = false

    init(item: CommItem, local: String?, sender: String, removable: Bool) {
        self.item = item
        self.local = local
        super.init(frame: .zero)
        let tm = ThemeManager.shared
        boxFill = { ThemeManager.shared.sidebar }

        let grip = NSTextField(labelWithString: "\u{2807}\u{2807}")     // the handle to drag it by
        grip.font = NSFont.boldSystemFont(ofSize: 12)
        grip.textColor = tm.secondaryText
        let icon = NSImageView()
        let img = (NSWorkspace.shared.icon(forFileType: item.isDir ? "public.folder" : (Paths.fileExtension(item.name).isEmpty ? "public.data" : Paths.fileExtension(item.name))).copy() as? NSImage) ?? NSImage()
        img.size = NSSize(width: 16, height: 16)
        icon.image = img
        let name = NSTextField(labelWithString: item.name)
        name.font = NSFont.boldSystemFont(ofSize: 12)
        name.textColor = tm.text
        name.lineBreakMode = .byTruncatingMiddle
        let whereText: String
        if let l = local {
            whereText = Paths.parent(l)
        } else if let s = item.share {
            whereText = "not mounted here: " + ([s.share] + (s.rel.isEmpty ? [] : [Paths.parent(s.rel)])).filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
        } else {
            whereText = "on \(sender)'s own disk"
        }
        let place = NSTextField(labelWithString: whereText)
        place.font = NSFont.systemFont(ofSize: 11)
        place.textColor = tm.secondaryText
        place.lineBreakMode = .byTruncatingMiddle
        var views: [NSView] = [grip, icon, name, place]
        if removable {
            let x = NSButton(title: "\u{00D7}", target: self, action: #selector(remove(_:)))
            x.isBordered = false
            x.attributedTitle = NSAttributedString(string: "\u{00D7}", attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: tm.secondaryText])
            x.toolTip = "Take it out of the message"
            views.append(x)
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        for l in [name, place] {
            l.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        }
        place.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 150), for: .horizontal)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if local == nil { alphaValue = 0.55 }
        toolTip = local.map { "\($0)\nClick: new window. Drag the handle onto a pane: that pane shows it. Right-click: more." }
            ?? "This path is not on a share mounted on this Mac."
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func remove(_ sender: Any?) { onRemove?() }

    /// Clicks and drags anywhere on it are its own (the labels inside don't take them); the remove button keeps its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let v = super.hitTest(point) else { return nil }
        return v is NSButton ? v : self
    }

    override func resetCursorRects() {
        if local != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        downAt = convert(event.locationInWindow, from: nil)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, !dragged, let l = local else { return }
        let p = convert(event.locationInWindow, from: nil)
        if abs(p.x - start.x) + abs(p.y - start.y) < 4 { return }
        dragged = true
        let pb = NSPasteboardItem()
        pb.setPropertyList(["path": l, "dir": item.isDir], forType: CommDrag.type)
        let di = NSDraggingItem(pasteboardWriter: pb)
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        di.setDraggingFrame(bounds, contents: image)
        _ = beginDraggingSession(with: [di], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downAt = nil }
        guard downAt != nil, !dragged else { return }
        guard let l = local else { NSSound.beep(); return }
        CommDrag.openInNewWindow(l, isDir: item.isDir)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? .generic : []
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let open = m.addItem(withTitle: "Open in New Window", action: #selector(openNew(_:)), keyEquivalent: "")
        let pane = m.addItem(withTitle: "Open in Active Pane", action: #selector(openPane(_:)), keyEquivalent: "")
        m.addItem(NSMenuItem.separator())
        let copy = m.addItem(withTitle: "Copy Path", action: #selector(copyPath(_:)), keyEquivalent: "")
        let fwd = m.addItem(withTitle: "Add to Message", action: #selector(forward(_:)), keyEquivalent: "")
        for i in [open, pane, copy, fwd] { i.target = self }
        open.isEnabled = local != nil
        pane.isEnabled = local != nil
        fwd.isEnabled = local != nil
        m.autoenablesItems = false
        return m
    }

    @objc private func openNew(_ sender: Any?) { if let l = local { CommDrag.openInNewWindow(l, isDir: item.isDir) } }
    @objc private func openPane(_ sender: Any?) { if let l = local { CommDrag.openInActivePane(l, isDir: item.isDir) } }
    @objc private func copyPath(_ sender: Any?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(local ?? item.path, forType: .string)
    }
    @objc private func forward(_ sender: Any?) {
        if let l = local { CommWindow.current?.addPending([(path: l, isDir: item.isDir)]) }
    }
}

// MARK: - One message in the history

final class CommMessageView: CommBox {
    private(set) var message: CommMessage
    private let header = NSTextField(labelWithString: "")
    private let text = NSTextField(wrappingLabelWithString: "")
    private let chips = NSStackView()
    private let stack = NSStackView()

    static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var key: String { return (message.outgoing ? "o:" : "i:") + message.id }

    init(_ m: CommMessage) {
        message = m
        super.init(frame: .zero)
        radius = 8
        header.font = NSFont.systemFont(ofSize: 11)
        header.lineBreakMode = .byTruncatingTail
        text.font = NSFont.systemFont(ofSize: 13)
        text.textColor = ThemeManager.shared.text
        text.isSelectable = true
        chips.orientation = .vertical
        chips.alignment = .leading
        chips.spacing = 4
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(header)
        stack.addArrangedSubview(text)
        stack.addArrangedSubview(chips)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        fill()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ m: CommMessage) {
        let itemsChanged = m.items != message.items
        message = m
        fillHeader()
        if itemsChanged { fill() }
    }

    func setWidth(_ w: CGFloat) {
        text.preferredMaxLayoutWidth = max(80, w - 24)
    }

    private func fillHeader() {
        let m = message
        let d = Date(timeIntervalSince1970: m.time)
        let when = Calendar.current.isDateInToday(d) ? CommMessageView.timeFormat.string(from: d) : CommMessageView.dayFormat.string(from: d)
        let s = NSMutableAttributedString()
        let bold = NSFont.boldSystemFont(ofSize: 11), plain = NSFont.systemFont(ofSize: 11)
        let tm = ThemeManager.shared
        if m.outgoing {
            s.append(NSAttributedString(string: "To: \(m.toAll ? "All" : m.toName)", attributes: [.font: bold, .foregroundColor: tm.accent]))
            s.append(NSAttributedString(string: "   \(when)", attributes: [.font: plain, .foregroundColor: tm.secondaryText]))
            var note = "", bad = false
            if m.state == "sending" {
                note = "sending\u{2026}"
            } else if !m.failed.isEmpty {
                note = "not delivered to " + m.failed.joined(separator: ", "); bad = true
            } else if m.delivered == 0 {
                note = "no other PhotoLab answering - not delivered"; bad = true
            } else if m.toAll {
                note = "delivered to \(m.delivered)"
            }
            if !note.isEmpty {
                s.append(NSAttributedString(string: "   " + note, attributes: [.font: plain, .foregroundColor: bad ? tm.error : tm.secondaryText]))
            }
            boxFill = { ThemeManager.shared.accent.withAlphaComponent(0.16) }
            boxBorder = { nil }
        } else {
            s.append(NSAttributedString(string: m.fromName.isEmpty ? "Another PhotoLab" : m.fromName, attributes: [.font: bold, .foregroundColor: tm.text]))
            s.append(NSAttributedString(string: m.toAll ? " to All" : " to you", attributes: [.font: plain, .foregroundColor: tm.secondaryText]))
            s.append(NSAttributedString(string: "   \(when)", attributes: [.font: plain, .foregroundColor: tm.secondaryText]))
            boxFill = { ThemeManager.shared.background }
            boxBorder = { ThemeManager.shared.separator }
        }
        header.attributedStringValue = s
    }

    private func fill() {
        fillHeader()
        text.stringValue = CommText.shown(message.text)     // alpha.95: a message-box message without its brackets
        text.isHidden = message.text.isEmpty
        for v in chips.arrangedSubviews { chips.removeArrangedSubview(v); v.removeFromSuperview() }
        let vols = VolumeRegistry.shared.volumes
        for it in message.items {
            let local = message.outgoing ? it.path : it.local(volumes: vols)
            chips.addArrangedSubview(CommChipView(item: it, local: local, sender: message.fromName, removable: false))
        }
        chips.isHidden = message.items.isEmpty
    }

    /// Paths not mounted when it came in may be now (a share mounted since): shown again.
    func refreshPlaces() {
        if !message.outgoing && !message.items.isEmpty { fill() }
    }
}

// MARK: - Views that take dropped paths

/// The history and the message line: dropped paths wait above the line.
final class CommDropView: NSView {
    var onPaths: (([(path: String, isDir: Bool)]) -> Void)?
    private var hot = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(CommDrag.dropTypes)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return op(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return op(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { hot = false }

    private func op(_ info: NSDraggingInfo) -> NSDragOperation {
        let ok = !CommDrag.paths(FileDrag.pasteboard(info)).isEmpty
        hot = ok
        return ok ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hot = false
        let p = CommDrag.paths(FileDrag.pasteboard(sender))
        if p.isEmpty { return false }
        onPaths?(p)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if hot {
            ThemeManager.shared.accent.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
            path.lineWidth = 2
            path.stroke()
        }
    }
}

/// The message line's field editor: paths dropped or pasted while typing join the message instead of
/// being typed in as text.
final class CommFieldEditor: NSTextView {
    var onPaths: (([(path: String, isDir: Bool)]) -> Void)?

    private func hasPaths(_ pb: NSPasteboard) -> Bool { return !CommDrag.paths(pb).isEmpty }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return hasPaths(FileDrag.pasteboard(sender)) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return hasPaths(FileDrag.pasteboard(sender)) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = CommDrag.paths(FileDrag.pasteboard(sender))
        if p.isEmpty { return super.performDragOperation(sender) }
        onPaths?(p)
        return true
    }

    override func paste(_ sender: Any?) {
        let p = CommDrag.paths(NSPasteboard.general)
        if p.isEmpty { super.paste(sender) } else { onPaths?(p) }
    }
}

/// The table of Macs: paths dropped on a row go to that Mac (or All) at once.
final class CommMacTable: NSTableView {
    override func menu(for event: NSEvent) -> NSMenu? { return nil }
}

// MARK: - The window

final class CommWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static var current: CommWindow?

    static var isOpen: Bool {
        guard let w = current?.window else { return false }
        return w.isVisible && !w.isMiniaturized
    }

    static var isKey: Bool { return current?.window?.isKeyWindow ?? false }

    static func show() {
        let c = current ?? CommWindow()
        current = c
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        c.window?.makeFirstResponder(c.field)
        CommToast.shared.hide()
        CommCenter.shared.markRead()
        c.scrollToEnd()
    }

    private let macTable = CommMacTable()
    private var macs: [CommMac] = []
    /// Who the next message goes to: "" = All, else a Mac's id.
    private var toID = ""
    private var toName = "All"

    private let historyScroll = NSScrollView()
    private let historyDoc = CommHistoryDocument()
    private let historyStack = NSStackView()
    private var views: [String: CommMessageView] = [:]
    private let emptyNote = NSTextField(wrappingLabelWithString: "Drop files or folders here or on the line below, type a note and press Return. Drop them on a Mac (or All) on the left to send them at once.")

    private let pendingStack = NSStackView()
    private var pending: [CommItem] = []
    private let toLabel = NSTextField(labelWithString: "To: All")
    fileprivate let field = NSTextField()
    private let fieldEditor = CommFieldEditor()
    private let sendButton = NSButton(title: "Send", target: nil, action: nil)
    private let offNote = NSTextField(wrappingLabelWithString: "")
    /// alpha.108 (user): Keep on top - above PhotoLab's own windows only (palette-like, WindowLevels);
    /// remembered per Mac.
    private let onTopBox = NSButton(checkboxWithTitle: "Keep on top", target: nil, action: nil)
    static let keepOnTopKey = "comm.keepOnTop"
    static var keepOnTop: Bool {
        get { return UserDefaults.standard.bool(forKey: keepOnTopKey) }
        set { UserDefaults.standard.set(newValue, forKey: keepOnTopKey) }
    }
    private var observers: [NSObjectProtocol] = []

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Comm"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 520, height: 320)
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabComm") { w.center() }
        w.setFrameAutosaveName("PhotoLabComm")
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .photoLabCommChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadHistory() })
        observers.append(nc.addObserver(forName: .photoLabLabChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadMacs() })
        observers.append(nc.addObserver(forName: .findThemeChanged, object: nil, queue: .main) { [weak self] _ in self?.applyTheme() })
        applyTheme()
        reloadMacs()
    }

    @objc private func toggleOnTop(_ sender: NSButton) {
        CommWindow.keepOnTop = sender.state == .on
        App.log.info("COMM keep on top: \(CommWindow.keepOnTop ? "ON" : "OFF")")
        if !CommWindow.keepOnTop, window?.level == .floating { window?.level = .normal }
        WindowLevels.apply()
    }

    /// alpha.87: the window takes PhotoLab's theme like the other windows (its appearance and colours),
    /// and again when the theme changes: the history is made again in the new colours.
    private func applyTheme() {
        let tm = ThemeManager.shared
        window?.appearance = tm.appearance
        window?.backgroundColor = tm.sidebar
        macTable.backgroundColor = tm.sidebar
        offNote.textColor = tm.secondaryText
        emptyNote.textColor = tm.secondaryText
        for v in historyStack.arrangedSubviews { historyStack.removeArrangedSubview(v); v.removeFromSuperview() }
        views = [:]
        reloadHistory()
        macTable.reloadData()
        showPending()
        updateTo()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }

    private func build() {
        guard let content = window?.contentView else { return }
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(split)
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            split.topAnchor.constraint(equalTo: content.topAnchor),
            split.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        // Left: All + the Macs.
        let left = NSView(frame: NSRect(x: 0, y: 0, width: 190, height: 540))
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mac"))
        col.resizingMask = .autoresizingMask
        macTable.addTableColumn(col)
        macTable.headerView = nil
        macTable.rowHeight = 24
        macTable.dataSource = self
        macTable.delegate = self
        macTable.allowsEmptySelection = false
        macTable.registerForDraggedTypes(CommDrag.dropTypes)
        macTable.setDraggingSourceOperationMask([], forLocal: false)
        let macScroll = NSScrollView()
        macScroll.documentView = macTable
        macScroll.hasVerticalScroller = true
        macScroll.drawsBackground = false
        macScroll.translatesAutoresizingMaskIntoConstraints = false
        offNote.font = NSFont.systemFont(ofSize: 11)
        offNote.translatesAutoresizingMaskIntoConstraints = false
        offNote.setContentHuggingPriority(.required, for: .vertical)
        offNote.setContentCompressionResistancePriority(.required, for: .vertical)
        onTopBox.target = self
        onTopBox.action = #selector(toggleOnTop(_:))
        onTopBox.state = CommWindow.keepOnTop ? .on : .off
        onTopBox.controlSize = .small
        onTopBox.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        onTopBox.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(macScroll)
        left.addSubview(offNote)
        left.addSubview(onTopBox)
        NSLayoutConstraint.activate([
            macScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            macScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            macScroll.topAnchor.constraint(equalTo: left.topAnchor),
            offNote.topAnchor.constraint(equalTo: macScroll.bottomAnchor, constant: 6),
            offNote.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 10),
            offNote.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -10),
            onTopBox.topAnchor.constraint(equalTo: offNote.bottomAnchor, constant: 6),
            onTopBox.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 10),
            onTopBox.trailingAnchor.constraint(lessThanOrEqualTo: left.trailingAnchor, constant: -10),
            onTopBox.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -8),
        ])

        // Right: the history over the message line.
        let right = CommDropView(frame: NSRect(x: 0, y: 0, width: 590, height: 540))
        right.onPaths = { [weak self] p in self?.addPending(p) }
        historyStack.orientation = .vertical
        historyStack.alignment = .leading
        historyStack.spacing = 8
        historyStack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        historyStack.translatesAutoresizingMaskIntoConstraints = false
        historyDoc.translatesAutoresizingMaskIntoConstraints = false
        historyDoc.addSubview(historyStack)
        historyDoc.onWidth = { [weak self] w in self?.widthChanged(w) }
        historyScroll.documentView = historyDoc
        historyScroll.hasVerticalScroller = true
        historyScroll.drawsBackground = false
        historyScroll.translatesAutoresizingMaskIntoConstraints = false
        let clip = historyScroll.contentView
        NSLayoutConstraint.activate([
            historyDoc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            historyDoc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            historyDoc.topAnchor.constraint(equalTo: clip.topAnchor),
            historyStack.leadingAnchor.constraint(equalTo: historyDoc.leadingAnchor),
            historyStack.trailingAnchor.constraint(equalTo: historyDoc.trailingAnchor),
            historyStack.topAnchor.constraint(equalTo: historyDoc.topAnchor),
            historyStack.bottomAnchor.constraint(equalTo: historyDoc.bottomAnchor),
        ])
        let minHeight = historyDoc.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor)
        minHeight.priority = NSLayoutConstraint.Priority(rawValue: 250)
        minHeight.isActive = true
        emptyNote.font = NSFont.systemFont(ofSize: 12)

        pendingStack.orientation = .vertical
        pendingStack.alignment = .leading
        pendingStack.spacing = 3
        toLabel.font = NSFont.boldSystemFont(ofSize: 12)
        toLabel.setContentHuggingPriority(.required, for: .horizontal)
        field.placeholderString = "Message (Return sends; drop paths here)"
        field.delegate = self
        fieldEditor.isFieldEditor = true
        fieldEditor.onPaths = { [weak self] p in self?.addPending(p) }
        sendButton.target = self
        sendButton.action = #selector(sendNow(_:))
        sendButton.bezelStyle = .rounded
        let line = NSStackView(views: [toLabel, field, sendButton])
        line.orientation = .horizontal
        line.spacing = 8
        let compose = NSStackView(views: [pendingStack, line])
        compose.orientation = .vertical
        compose.alignment = .leading
        compose.spacing = 6
        compose.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 10, right: 10)
        compose.translatesAutoresizingMaskIntoConstraints = false
        line.translatesAutoresizingMaskIntoConstraints = false
        // alpha.87: only the history grows and shrinks with the window. alpha.84 left the history and the
        // message area at the same priority, so Auto Layout could give the spare height to either one
        // (the message area took over the window, then kept half of it after a resize).
        for st in [compose, line, pendingStack] {
            st.setHuggingPriority(.required, for: .vertical)
            st.setClippingResistancePriority(.required, for: .vertical)
        }
        historyScroll.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 1), for: .vertical)
        historyScroll.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 1), for: .vertical)
        let historyMin = historyScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120)
        historyMin.priority = NSLayoutConstraint.Priority(rawValue: 700)
        historyMin.isActive = true
        let rule = NSBox()
        rule.boxType = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(historyScroll)
        right.addSubview(rule)
        right.addSubview(compose)
        NSLayoutConstraint.activate([
            historyScroll.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            historyScroll.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            historyScroll.topAnchor.constraint(equalTo: right.topAnchor),
            rule.topAnchor.constraint(equalTo: historyScroll.bottomAnchor),
            rule.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            compose.topAnchor.constraint(equalTo: rule.bottomAnchor),
            compose.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            compose.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            compose.bottomAnchor.constraint(equalTo: right.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: compose.leadingAnchor, constant: 10),
            line.trailingAnchor.constraint(equalTo: compose.trailingAnchor, constant: -10),
            pendingStack.trailingAnchor.constraint(lessThanOrEqualTo: compose.trailingAnchor, constant: -10),
        ])

        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 260), forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 240), forSubviewAt: 1)
        left.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        right.widthAnchor.constraint(greaterThanOrEqualToConstant: 340).isActive = true
        DispatchQueue.main.async { split.setPosition(190, ofDividerAt: 0) }
    }

    // MARK: Macs

    private func reloadMacs() {
        macs = CommCenter.shared.macs()
        if !toID.isEmpty, !macs.contains(where: { $0.id == toID }) { toID = ""; toName = "All" }
        macTable.reloadData()
        let row = toID.isEmpty ? 0 : (macs.firstIndex { $0.id == toID }.map { $0 + 1 } ?? 0)
        macTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let net = LabNetwork.shared
        if !net.isOn {
            offNote.stringValue = "The lab network is off on this Mac (Window > Lab Network): nothing can be sent or received."
        } else if macs.isEmpty {
            offNote.stringValue = "No other PhotoLab found yet."
        } else {
            offNote.stringValue = "\(macs.filter { $0.ok }.count) of \(macs.count) answering. Drop paths on a Mac to send them at once."
        }
        updateTo()
    }

    private func updateTo() {
        toLabel.stringValue = "To: " + toName
        let tm = ThemeManager.shared
        if let m = macs.first(where: { $0.id == toID }), !m.ok { toLabel.textColor = tm.warning } else { toLabel.textColor = tm.accent }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return macs.count + 1 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("macCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CommMacCell) ?? CommMacCell()
        cell.identifier = id
        if row == 0 {
            cell.set(name: "All", ok: macs.contains { $0.ok }, isAll: true)
        } else if row - 1 < macs.count {
            cell.set(name: macs[row - 1].name, ok: macs[row - 1].ok, isAll: false)
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let r = macTable.selectedRow
        if r <= 0 || r - 1 >= macs.count { toID = ""; toName = "All" } else { toID = macs[r - 1].id; toName = macs[r - 1].name }
        updateTo()
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard row >= 0, row <= macs.count, !CommDrag.paths(FileDrag.pasteboard(info)).isEmpty else { return [] }
        tableView.setDropRow(row, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let p = CommDrag.paths(FileDrag.pasteboard(info))
        guard !p.isEmpty, row >= 0, row <= macs.count else { return false }
        let to: CommMac? = row == 0 ? nil : macs[row - 1]
        let items = p.map { CommCenter.item(path: $0.path, isDir: $0.isDir) }
        DispatchQueue.main.async { CommCenter.shared.send(text: "", items: items, to: to) }
        return true
    }

    // MARK: History

    private func reloadHistory() {
        let list = CommCenter.shared.history
        let wasAtEnd = isAtEnd()
        let lastBefore = historyStack.arrangedSubviews.last as? CommMessageView
        var keep: [String: CommMessageView] = [:]
        var ordered: [NSView] = []
        let width = historyScroll.contentView.bounds.width
        for m in list {
            let k = (m.outgoing ? "o:" : "i:") + m.id
            let v: CommMessageView
            if let have = views[k] { have.update(m); v = have } else { v = CommMessageView(m); v.setWidth(width - 20) }
            keep[k] = v
            ordered.append(v)
        }
        views = keep
        if list.isEmpty { ordered = [emptyNote] }
        if historyStack.arrangedSubviews != ordered {
            for v in historyStack.arrangedSubviews { historyStack.removeArrangedSubview(v); v.removeFromSuperview() }
            for v in ordered {
                historyStack.addArrangedSubview(v)
                if v !== emptyNote { v.widthAnchor.constraint(equalTo: historyStack.widthAnchor, constant: -20).isActive = true }
            }
        }
        window?.title = CommCenter.shared.unread > 0 && !(window?.isKeyWindow ?? false) ? "Comm (\(CommCenter.shared.unread) new)" : "Comm"
        let newLast = historyStack.arrangedSubviews.last as? CommMessageView
        if newLast !== lastBefore && (wasAtEnd || newLast?.message.outgoing == true) { scrollToEnd() }
    }

    private func widthChanged(_ w: CGFloat) {
        for v in views.values { v.setWidth(w - 20) }
        emptyNote.preferredMaxLayoutWidth = max(80, w - 20)
    }

    private func isAtEnd() -> Bool {
        let clip = historyScroll.contentView
        return clip.bounds.maxY >= historyDoc.frame.height - 40
    }

    fileprivate func scrollToEnd() {
        historyDoc.layoutSubtreeIfNeeded()
        DispatchQueue.main.async {
            let clip = self.historyScroll.contentView
            let y = max(0, self.historyDoc.frame.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: 0, y: y))
            self.historyScroll.reflectScrolledClipView(clip)
        }
    }

    // MARK: The message

    /// Paths join the message being written (shown above the line until Send).
    func addPending(_ paths: [(path: String, isDir: Bool)]) {
        for p in paths {
            let it = CommCenter.item(path: p.path, isDir: p.isDir)
            if !pending.contains(where: { $0.path == it.path }) && pending.count < CommMessage.maxItems { pending.append(it) }
        }
        showPending()
        window?.makeFirstResponder(field)
        if let ed = field.currentEditor() { ed.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0) }
    }

    private func showPending() {
        for v in pendingStack.arrangedSubviews { pendingStack.removeArrangedSubview(v); v.removeFromSuperview() }
        let shown = pending.prefix(6)
        for (i, it) in shown.enumerated() {
            let chip = CommChipView(item: it, local: it.path, sender: "", removable: true)
            chip.onRemove = { [weak self] in
                guard let s = self, i < s.pending.count else { return }
                s.pending.remove(at: i)
                s.showPending()
            }
            pendingStack.addArrangedSubview(chip)
        }
        if pending.count > shown.count {
            let more = NSTextField(labelWithString: "and \(pending.count - shown.count) more")
            more.textColor = ThemeManager.shared.secondaryText
            pendingStack.addArrangedSubview(more)
        }
        pendingStack.isHidden = pending.isEmpty
    }

    @objc private func sendNow(_ sender: Any?) {
        let text = field.stringValue
        // alpha.95 (user): "/clear" clears the history on every PhotoLab (whoever is picked on the left).
        if CommText.isClear(text) && pending.isEmpty {
            CommCenter.shared.clearEverywhere()
            field.stringValue = ""
            return
        }
        let to: CommMac? = toID.isEmpty ? nil : macs.first { $0.id == toID }
        if !toID.isEmpty && to == nil { NSSound.beep(); return }
        guard CommCenter.shared.send(text: text, items: pending, to: to) else { NSSound.beep(); return }
        field.stringValue = ""
        pending = []
        showPending()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { sendNow(nil); return true }
        return false
    }

    // MARK: Window

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        if let c = client as? NSTextField, c === field { return fieldEditor }
        return nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        CommCenter.shared.markRead()
        CommToast.shared.hide()
        window?.title = "Comm"
        for v in views.values { v.refreshPlaces() }
    }
}

/// The history's document view: flipped (top first); tells the window its width.
final class CommHistoryDocument: NSView {
    var onWidth: ((CGFloat) -> Void)?
    private var lastWidth: CGFloat = -1
    override var isFlipped: Bool { return true }
    override func layout() {
        super.layout()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            onWidth?(bounds.width)
        }
    }
}

/// A row of the Macs list: a light (answering or not) and the name.
final class CommMacCell: NSTableCellView {
    private let dot = CommBox()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        dot.radius = 4
        dot.boxBorder = { nil }
        dot.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        addSubview(dot)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(name: String, ok: Bool, isAll: Bool) {
        label.stringValue = name
        label.font = isAll ? NSFont.boldSystemFont(ofSize: 13) : NSFont.systemFont(ofSize: 13)
        let tm = ThemeManager.shared
        label.textColor = ok || isAll ? tm.text : tm.secondaryText
        dot.boxFill = { isAll ? ThemeManager.shared.accent : ok ? NSColor.systemGreen : ThemeManager.shared.separator }
    }
}
