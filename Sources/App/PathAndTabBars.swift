// PathAndTabBars.swift
// Path bar (clickable breadcrumbs that turn into an editable path field) and the tab bar.

import AppKit

protocol PathBarDelegate: class {
    func pathBarNavigate(_ path: String)
    func pathBarSubmit(_ text: String)
    /// 1.0.0-alpha.6: files dropped on a folder of the path bar (same copy/move as any other drop).
    func pathBarDrop(_ paths: [String], into folder: String, move: Bool)
    /// alpha.36 (user): the right-click menu of a folder in the path bar.
    func pathBarMenu(for folder: String) -> NSMenu?
}

final class PathBarView: FillView, NSTextFieldDelegate {
    weak var delegate: PathBarDelegate?
    private let stack = NSStackView()
    /// alpha.38 (user): the crumbs scroll sideways. When the path is wider than the bar, the folder you
    /// are in stays in view and the top folders go off the left; a sideways scroll (or the wheel) shows
    /// them, and the bar goes back to the end when the pointer leaves it.
    private let scroll = PathScrollView()
    private let doc = NSView()
    private let field = NSTextField()
    private(set) var path = "/"
    private(set) var isEditing = false
    private var anchoredWidth: CGFloat = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.detachesHiddenViews = true
        // Keeps its natural width (the crumbs never stretch to fill the bar).
        stack.setHuggingPriority(NSLayoutConstraint.Priority(rawValue: 800), for: .horizontal)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .allowed
        scroll.contentView.drawsBackground = false
        addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // alpha.45 (user): the strip is laid out by frame - the crumbs at their own width from the left
        // (constraints stretched the gap after the first crumb in a wide bar).
        doc.translatesAutoresizingMaskIntoConstraints = true
        scroll.documentView = doc
        doc.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = true
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = true
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingHead
        field.delegate = self
        field.isHidden = true
        field.placeholderString = "Type a path (~/Pictures, /Volumes/Drive) or a network address (\\\\192.168.1.10\\Share, smb://server/share)"
        addSubview(field)
        field.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        applyTheme()
    }

    required init?(coder decoder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        fillColor = tm.background
        field.backgroundColor = tm.background
        field.textColor = tm.text
        field.font = tm.font
        rebuild()
    }

    func setPath(_ p: String) {
        // alpha.107: an empty Contact Sheet tab shows no path.
        if p == BrowserPane.emptySheet { setCrumbs([], editText: ""); return }
        // 1.0.0-alpha.22 Archives: "Archives > drive > folder" (virtual paths: clickable, not draggable).
        if ArchiveCatalog.isArchive(p) {
            setCrumbs(ArchiveCatalog.shared.crumbs(p), editText: ArchiveCatalog.shared.displayPath(p))
            return
        }
        // 1.0.0-alpha.134: "Elvis > zone > folder".
        if ElvisCatalog.isElvis(p) {
            setCrumbs(ElvisCatalog.shared.crumbs(p), editText: ElvisCatalog.shared.displayPath(p))
            return
        }
        path = p
        customCrumbs = nil
        if !isEditing { rebuild() }
    }

    /// 0.16: crumbs that aren't a local path (an FTP pane). `editText` is what typing starts from.
    private var customCrumbs: [(name: String, path: String)]? = nil

    func setCrumbs(_ c: [(name: String, path: String)], editText: String) {
        path = editText
        customCrumbs = c
        if !isEditing { rebuild() }
    }

    /// Breadcrumbs. Paths under /Volumes start at the volume name.
    private func rebuild() {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let tm = ThemeManager.shared
        var crumbs: [(name: String, path: String)]
        if let c = customCrumbs {
            crumbs = c
        } else {
            crumbs = Paths.crumbs(path)
            var rootTitle = "Macintosh HD"
            if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]), let n = v.volumeName { rootTitle = n }
            if crumbs.count >= 3 && crumbs[1].path == "/Volumes" {
                crumbs = Array(crumbs.dropFirst(2))
            } else {
                crumbs[0] = (rootTitle, "/")
            }
        }
        // alpha.38: every folder (the bar scrolls; no "..." for long paths).
        let shown: [(name: String, path: String)?] = crumbs.map { Optional($0) }
        for (i, c) in shown.enumerated() {
            if i > 0 {
                let sep = makeLabel("\u{203A}")
                sep.textColor = tm.secondaryText
                sep.font = tm.font
                stack.addArrangedSubview(sep)
            }
            guard let crumb = c else {
                let dots = makeLabel("\u{2026}")
                dots.textColor = tm.secondaryText
                dots.font = tm.font
                stack.addArrangedSubview(dots)
                continue
            }
            // Full names; the button shortens a name only when the bar really runs out of room.
            let title = crumb.name
            let b = PathCrumbButton(title: title, target: self, action: #selector(crumbClicked(_:)))
            b.isBordered = false
            b.setButtonType(.momentaryChange)
            b.toolTip = crumb.path
            b.applyTheme(title)
            b.identifier = itemID(crumb.path)
            // 1.0.0-alpha.5: local folders can be dragged out (not FTP crumbs).
            b.dragPath = customCrumbs == nil && crumb.path.hasPrefix("/") ? crumb.path : nil
            // 1.0.0-alpha.6: and they take drops (files dragged onto a folder go into it).
            if b.dragPath != nil {
                b.registerForDraggedTypes(FileDrag.types)
                b.onDrop = { [weak self] paths, dest, move in self?.delegate?.pathBarDrop(paths, into: dest, move: move) }
                b.onMenu = { [weak self] folder in self?.delegate?.pathBarMenu(for: folder) }
            }
            let isLast = i == shown.count - 1
            b.attributedTitle = attributed(title, font: isLast ? tm.boldFont : tm.font, color: isLast ? tm.text : tm.secondaryText)
            // alpha.38: full names (the bar scrolls instead of shortening them).
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(b)
        }
        for v in stack.arrangedSubviews { v.setContentCompressionResistancePriority(.required, for: .horizontal) }
        anchoredWidth = -1
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layoutStrip()
        if bounds.width != anchoredWidth {
            anchoredWidth = bounds.width
            DispatchQueue.main.async { [weak self] in self?.scrollToEnd() }   // after this layout pass
        }
    }

    /// The crumbs at their natural width from the left; the strip at least as wide as the bar.
    private func layoutStrip() {
        let clipSize = scroll.contentView.bounds.size
        let fit = stack.fittingSize
        let w = ceil(max(fit.width, clipSize.width))
        let h = max(clipSize.height, 1)
        if doc.frame.size != NSSize(width: w, height: h) { doc.setFrameSize(NSSize(width: w, height: h)) }
        let sf = NSRect(x: 0, y: floor((h - fit.height) / 2), width: ceil(fit.width), height: ceil(fit.height))
        if stack.frame != sf { stack.frame = sf }
    }

    /// Show the end of the path (the folder you are in) when the path is wider than the bar;
    /// otherwise the path starts at the left.
    func scrollToEnd() {
        layoutSubtreeIfNeeded()
        layoutStrip()
        anchoredWidth = bounds.width
        let clip = scroll.contentView
        let x = max(0, doc.frame.width - clip.bounds.width)
        clip.scroll(to: NSPoint(x: x, y: 0))
        scroll.reflectScrolledClipView(clip)
    }

    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseExited(with event: NSEvent) {
        // After a glance at the top folders: back to the folder you are in.
        let clip = scroll.contentView
        let end = max(0, doc.frame.width - clip.bounds.width)
        if abs(clip.bounds.origin.x - end) < 1 { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            clip.animator().setBoundsOrigin(NSPoint(x: end, y: 0))
        }, completionHandler: { [weak self] in
            guard let s = self else { return }
            s.scroll.reflectScrolledClipView(s.scroll.contentView)
        })
    }

    @objc private func crumbClicked(_ sender: NSButton) {
        guard let p = sender.identifier?.rawValue else { return }
        delegate?.pathBarNavigate(p)
    }

    /// Clicking the empty part of the bar starts typing a path.
    override func mouseDown(with event: NSEvent) {
        beginEditing()
    }

    func beginEditing() {
        isEditing = true
        scroll.isHidden = true
        field.isHidden = false
        field.stringValue = path
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func endEditing() {
        guard isEditing else { return }
        isEditing = false
        field.isHidden = true
        scroll.isHidden = false
        rebuild()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let text = field.stringValue
            endEditing()
            delegate?.pathBarSubmit(text)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endEditing()
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    // Informal NSObject method in the 10.13 SDK (needs `override`); a protocol method in later SDKs.
    #if swift(>=4.2)
    func controlTextDidEndEditing(_ obj: Notification) {
        endEditing()
    }
    #else
    override func controlTextDidEndEditing(_ obj: Notification) {
        endEditing()
    }
    #endif
}

/// alpha.38: the path bar's sideways strip. Sideways scrolls (trackpad, Shift-wheel) move it as usual;
/// an up/down wheel moves it sideways too (a mouse has no sideways wheel). No scrollbars.
final class PathScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if abs(dx) >= abs(dy) { super.scrollWheel(with: event); return }
        let clip = contentView
        guard let doc = documentView else { return }
        let step = event.hasPreciseScrollingDeltas ? dy : dy * 12
        let maxX = max(0, doc.frame.width - clip.bounds.width)
        let x = min(maxX, max(0, clip.bounds.origin.x - step))
        clip.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(clip)
    }
}

/// 1.0.0-alpha.5: a folder in the path bar can be dragged out, as in Finder's path bar: onto an
/// application in the Dock (opens the folder with it), into Finder, Photoshop, a dialog... A click
/// still goes to the folder. Inside PhotoLab the drag only copies (never moves the folder you are in).
/// The drag image is the generic folder icon: nothing reads the folder (it may be on a share).
/// 1.0.0-alpha.6: also a drop target - files dragged onto a folder of the path bar go into it, with the
/// same rules as any drop in PhotoLab (same drive = move, other drive = copy, Option = copy,
/// Command = move; verified, never overwriting; onto itself or its own subfolder refused).
final class PathCrumbButton: ThemedButton, NSDraggingSource {
    /// The folder to drag; nil = not draggable (FTP crumbs).
    var dragPath: String?
    /// Files dropped on this folder: (paths, folder, move).
    var onDrop: (([String], String, Bool) -> Void)?
    /// alpha.36: the right-click menu for this folder.
    var onMenu: ((String) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let p = dragPath, let m = onMenu?(p) else { return super.menu(for: event) }
        return m
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let p = dragPath, let m = onMenu?(p) else { super.rightMouseDown(with: event); return }
        NSMenu.popUpContextMenu(m, with: event, for: self)
    }

    private func setDropHighlight(_ on: Bool) {
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = on ? ThemeManager.shared.selection.withAlphaComponent(0.55).cgColor : nil
    }

    private func dropOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let dest = dragPath, onDrop != nil else { return [] }
        let op = FileDrag.operation(info, sources: FileDrag.paths(info), dest: dest)
        setDropHighlight(!op.isEmpty)
        return op
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return dropOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return dropOperation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { setDropHighlight(false) }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { setDropHighlight(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let op = dropOperation(sender)
        setDropHighlight(false)
        guard let dest = dragPath, !op.isEmpty else { return false }
        onDrop?(FileDrag.paths(sender), dest, op == .move)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard let path = dragPath, let win = window else { super.mouseDown(with: event); return }
        // alpha.36: Control-click = right-click (the folder's menu).
        if event.modifierFlags.contains(.control), let m = onMenu?(path) {
            NSMenu.popUpContextMenu(m, with: event, for: self)
            return
        }
        let start = event.locationInWindow
        isHighlighted = true
        defer { isHighlighted = false }
        while let e = win.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if e.type == .leftMouseUp {
                // A click: go to the folder, as before (Cmd-click = new window, read from this event).
                if bounds.contains(convert(e.locationInWindow, from: nil)) { _ = sendAction(action, to: target) }
                return
            }
            let dx = e.locationInWindow.x - start.x, dy = e.locationInWindow.y - start.y
            if dx * dx + dy * dy >= 16 {
                beginDrag(path, event: event)
                return
            }
        }
    }

    private func beginDrag(_ path: String, event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: NSURL(fileURLWithPath: path))
        let icon = CustomIcons.shared.folderIcon
        let p = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32), contents: icon)
        App.log.info("DRAG 1 folder from the path bar")
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        FileDrag.addFilenames(session.draggingPasteboard, [path])
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? .copy : FileDrag.toOtherApps
    }
}

protocol TabBarDelegate: class {
    func tabBarSelect(_ index: Int)
    func tabBarClose(_ index: Int)
    func tabBarNew()
    /// alpha.101: the tab was dragged (past a few points) - it can be dropped on a bar, an edge or outside.
    func tabBarDrag(_ index: Int, event: NSEvent)
}

/// One tab: click to select, x to close; alpha.101: drag to move it (docs/LAYOUT.md 5).
final class TabChip: NSView {
    var index = 0
    var active = false
    var title = "" {
        didSet { needsDisplay = true }
    }
    /// alpha.139: an Elvis tab carries Elvis's blue line along its foot.
    var elvis = false
    weak var bar: TabBarView?
    private let closeButton: ThemedButton

    override init(frame frameRect: NSRect) {
        closeButton = makeButton("\u{00D7}", nil, #selector(TabChip.closeClicked(_:)), tip: "Close Tab")
        super.init(frame: frameRect)
        closeButton.target = self
        addSubview(closeButton)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder decoder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func applyTheme() {
        closeButton.applyTheme("\u{00D7}")
    }

    @objc func closeClicked(_ sender: Any?) {
        bar?.delegate?.tabBarClose(index)
    }

    override func mouseDown(with event: NSEvent) {
        guard let w = window else { bar?.delegate?.tabBarSelect(index); return }
        let start = event.locationInWindow
        while let e = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { bar?.delegate?.tabBarSelect(index); return }
            let p = e.locationInWindow
            if abs(p.x - start.x) > 5 || abs(p.y - start.y) > 5 {
                bar?.delegate?.tabBarDrag(index, event: e)
                return
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let tm = ThemeManager.shared
        let r = bounds.insetBy(dx: 2, dy: 3)
        let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        if active {
            tm.accent.withAlphaComponent(0.22).setFill()
            path.fill()
            tm.accent.setStroke()
        } else {
            tm.separator.setStroke()
        }
        path.lineWidth = 1
        path.stroke()
        if elvis {
            ElvisWatermark.blue.setFill()
            NSRect(x: r.minX + 5, y: isFlipped ? r.maxY - 2.5 : r.minY + 0.5, width: max(0, r.width - 10), height: 2).fill()
        }
        let t = attributed(title, font: active ? tm.boldFont : tm.font, color: active ? tm.text : tm.secondaryText)
        let s = t.size()
        let maxW = r.width - 40
        let w = min(s.width, maxW)
        let tr = NSRect(x: r.midX - w / 2, y: r.midY - s.height / 2, width: max(0, w), height: s.height)
        t.draw(with: tr, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], context: nil)
    }
}

final class TabBarView: FillView {
    weak var delegate: TabBarDelegate?
    private let stack = NSStackView()
    private var newButton: ThemedButton!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 0
        addSubview(stack)
        newButton = makeButton("+", self, #selector(newClicked(_:)), tip: "New Tab")
        addSubview(newButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        newButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.trailingAnchor.constraint(equalTo: newButton.leadingAnchor, constant: -4),
            newButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            newButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            newButton.widthAnchor.constraint(equalToConstant: 20),
        ])
    }

    required init?(coder decoder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func newClicked(_ sender: Any?) {
        delegate?.tabBarNew()
    }

    /// alpha.101: the gap between tabs nearest `p` (in this bar's coordinates): 0 = before the first tab.
    func gap(at p: NSPoint) -> Int {
        let chips = stack.arrangedSubviews
        for (i, c) in chips.enumerated() {
            let f = c.convert(c.bounds, to: self)
            if p.x < f.midX { return i }
        }
        return chips.count
    }

    func setTabs(_ titles: [String], active: Int, elvis: [Bool] = []) {
        let tm = ThemeManager.shared
        fillColor = tm.sidebar
        bottomLine = tm.separator
        newButton.applyTheme("+")
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        for (i, t) in titles.enumerated() {
            let chip = TabChip(frame: NSRect(x: 0, y: 0, width: 120, height: 26))
            chip.index = i
            chip.active = i == active
            chip.title = t
            chip.elvis = i < elvis.count && elvis[i]
            chip.bar = self
            chip.applyTheme()
            stack.addArrangedSubview(chip)
            chip.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
        }
    }
}
