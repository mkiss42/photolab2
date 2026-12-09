// BrowserWindowController.swift
// One Find window: the sidebar, one or more browser panes, and the inspector.
// - Panes sit side by side when there is room (each at least `minimumWidth`), otherwise stacked;
//   side by side each pane's width can be dragged; stacked panes keep equal heights. Opening a pane keeps the window size unless
//   the panes can't fit at all; then the window grows (never beyond the screen).
// - The sidebar collapses by dragging its divider to the left edge, or Option-Cmd-S.
// - The inspector sits at the right edge and follows the focused pane; showing it widens the window
//   instead of squeezing the panes.

import AppKit

final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate, SidebarDelegate {
    let undoStack = UndoManager()
    let sidebar = SidebarController()
    let inspector = InspectorController()
    private(set) var panes: [BrowserPane] = []
    private(set) weak var focusedPane: BrowserPane?

    private let outer = ThemedSplitView()
    private let sidebarPane = FillView()
    private let workArea = FillView()
    /// alpha.101 (docs/LAYOUT.md 4): the panes' area. It holds one pane, or nested split views built from
    /// `layout` (PaneLayout); the split views are made again whenever the tree changes.
    private let paneArea = NSView()
    private var layout = PaneLayout.leaf(0)
    private var byID: [Int: BrowserPane] = [:]
    private var nextPaneID = 1
    private var splitViews: [ThemedSplitView] = []
    private var rootView: NSView?
    private var inspectorWidth: NSLayoutConstraint!
    /// alpha.139: the Elvis Tools panel's place when docked - between the panes and the inspector (0 wide when empty).
    private let toolsDock = NSView()
    private var toolsWidth: NSLayoutConstraint?
    private var observers: [NSObjectProtocol] = []
    private var lastSidebarWidth: CGFloat = 190
    /// 0.16 Glass under the sidebar.
    private var sidebarGlass: GlassBacking?
    /// The outermost split runs top to bottom (kept in saved windows for older PhotoLabs).
    var preferStacked: Bool { return !layout.isLeaf && !layout.vertical }
    static let maxPanes = 6

    var onClose: ((BrowserWindowController) -> Void)?

    /// The focused pane (there is always at least one).
    var pane: BrowserPane { return focusedPane ?? panes[0] }
    var currentPath: String { return pane.currentPath }
    var focusView: NSView { return pane.focusView }

    /// alpha.106 (user): the floating Contact Sheet window - an ordinary window (full bar, view buttons,
    /// splits) whose sidebar is always hidden; its frame is remembered, Esc hides it, and it is not reopened at
    /// launch. It takes "Open in Contact Sheet" only while one of its panes shows a Contact Sheet.
    let isFloatingSheet: Bool
    /// alpha.106: the pane that takes "Open in Contact Sheet" in a floating sheet window - the focused pane if it
    /// shows a Contact Sheet, else the first that does; nil = none does (the window then is no floating sheet).
    var sheetPane: BrowserPane? {
        if let f = focusedPane, f.isContactSheet { return f }
        return panes.first { $0.isContactSheet }
    }
    /// No sidebar: the floating Contact Sheet and the combo window (which has its own tree).
    var noSidebar: Bool { return isFloatingSheet || isCombo }
    /// alpha.80 (P13): the combo window - favourites over a folder tree, the tabbed contact sheet, and the
    /// inspector with a tools area under it; every column and split resizable; no sidebar.
    let isCombo: Bool
    let combo: ComboSidebar?
    private let rightPanel = ThemedSplitView()
    private let toolsArea = FillView()

    init(path: String, contactSheet: Bool = false, combo isCombo: Bool = false) {
        self.isCombo = isCombo
        combo = isCombo ? ComboSidebar() : nil
        isFloatingSheet = contactSheet && !isCombo
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 520, height: 300)
        super.init(window: w)
        if isCombo { inspector.enablePhotoInfo() }   // alpha.95: File Info in the info column
        // AppKit would otherwise offset ("cascade") each new window, knocking it out of its quarter.
        shouldCascadeWindows = false
        w.delegate = self
        buildUI()
        let first = BrowserPane(path: path, host: self)
        first.layoutID = 0
        byID[0] = first
        layout = .leaf(0)
        applyLayout(grow: false)
        focus(first)
        observe()
        applyTheme()
        sidebar.rebuild(currentPath: path)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Layout

    private func buildUI() {
        guard let w = window, let content = w.contentView else { return }
        if isCombo { buildComboUI(content); return }
        outer.isVertical = true
        outer.dividerStyle = .thin
        outer.delegate = self
        content.addSubview(outer)
        outer.pinEdges(to: content)
        sidebarPane.frame = NSRect(x: 0, y: 0, width: 190, height: 600)
        workArea.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        if !noSidebar { outer.addSubview(sidebarPane) }
        outer.addSubview(workArea)
        sidebarPane.addSubview(sidebar.scroll)
        // alpha.53 (P23): the Plugins icon at the bottom left, under the sidebar.
        let plugins = PluginsButton()
        plugins.translatesAutoresizingMaskIntoConstraints = false
        sidebar.scroll.translatesAutoresizingMaskIntoConstraints = false
        sidebarPane.addSubview(plugins)
        NSLayoutConstraint.activate([
            sidebar.scroll.topAnchor.constraint(equalTo: sidebarPane.topAnchor),
            sidebar.scroll.leadingAnchor.constraint(equalTo: sidebarPane.leadingAnchor),
            sidebar.scroll.trailingAnchor.constraint(equalTo: sidebarPane.trailingAnchor),
            sidebar.scroll.bottomAnchor.constraint(equalTo: sidebarPane.bottomAnchor, constant: -28),
            plugins.leadingAnchor.constraint(equalTo: sidebarPane.leadingAnchor, constant: 10),
            plugins.bottomAnchor.constraint(equalTo: sidebarPane.bottomAnchor, constant: -4),
            plugins.widthAnchor.constraint(equalToConstant: 24),
            plugins.heightAnchor.constraint(equalToConstant: 22),
        ])
        sidebarGlass = GlassBacking(in: sidebarPane)
        sidebar.delegate = self

        for v in [paneArea, toolsDock, inspector.view] as [NSView] {
            workArea.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        let tw = toolsDock.widthAnchor.constraint(equalToConstant: 0)
        toolsWidth = tw
        inspectorWidth = inspector.view.widthAnchor.constraint(equalToConstant: Prefs.showInspector ? InspectorController.width : 0)
        inspector.view.isHidden = !Prefs.showInspector
        NSLayoutConstraint.activate([
            paneArea.topAnchor.constraint(equalTo: workArea.topAnchor),
            paneArea.bottomAnchor.constraint(equalTo: workArea.bottomAnchor),
            paneArea.leadingAnchor.constraint(equalTo: workArea.leadingAnchor),
            paneArea.trailingAnchor.constraint(equalTo: toolsDock.leadingAnchor),
            toolsDock.topAnchor.constraint(equalTo: workArea.topAnchor),
            toolsDock.bottomAnchor.constraint(equalTo: workArea.bottomAnchor),
            toolsDock.trailingAnchor.constraint(equalTo: inspector.view.leadingAnchor),
            tw,
            inspector.view.topAnchor.constraint(equalTo: workArea.topAnchor),
            inspector.view.bottomAnchor.constraint(equalTo: workArea.bottomAnchor),
            inspector.view.trailingAnchor.constraint(equalTo: workArea.trailingAnchor),
            inspectorWidth,
        ])
    }

    /// alpha.80 (P13): tree | contact sheet | inspector over tools, in one split view (15 / 70 / 15 % at first).
    private func buildComboUI(_ content: NSView) {
        guard let cs = combo else { return }
        outer.isVertical = true
        outer.dividerStyle = .thin
        outer.delegate = self
        content.addSubview(outer)
        outer.pinEdges(to: content)
        cs.split.frame = NSRect(x: 0, y: 0, width: 180, height: 600)
        workArea.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        rightPanel.frame = NSRect(x: 0, y: 0, width: 220, height: 600)
        outer.addSubview(cs.split)
        outer.addSubview(workArea)
        outer.addSubview(rightPanel)
        cs.onOpen = { [weak self] path, recursive in self?.comboOpen(path, recursive: recursive) }

        workArea.addSubview(paneArea)
        paneArea.pinEdges(to: workArea)

        // Right: the inspector (metadata + file) over a tools area, collapsed until there are tools.
        rightPanel.isVertical = false
        rightPanel.dividerStyle = .thin
        rightPanel.delegate = self
        inspector.view.frame = NSRect(x: 0, y: 0, width: 220, height: 600)
        toolsArea.frame = NSRect(x: 0, y: 0, width: 220, height: 0)
        rightPanel.addSubview(inspector.view)
        rightPanel.addSubview(toolsArea)
        inspector.view.isHidden = false
        inspectorWidth = inspector.view.widthAnchor.constraint(equalToConstant: InspectorController.width)   // not used here
        let hint = NSTextField(wrappingLabelWithString: "Tools will appear here.")
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false
        toolsArea.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: toolsArea.centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: toolsArea.centerYAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo: toolsArea.widthAnchor, constant: -16),
        ])
    }

    /// alpha.80: a folder from the combo window's left column, in a new tab of its contact sheet.
    func comboOpen(_ path: String, recursive: Bool, select: [String] = []) {
        pane.comboOpen(path, recursive: recursive, select: select)
        window?.makeFirstResponder(pane.grid)
        App.log.info("Combo window: folder opened" + (recursive ? " with all subfolders" : ""))
    }

    /// Called once the window has its final frame (after placement).
    func finishLayout() {
        window?.contentView?.layoutSubtreeIfNeeded()
        outer.adjustSubviews()
        if isCombo {
            let t = outer.dividerThickness
            let w = outer.bounds.width - 2 * t
            let f = Prefs.comboFractions
            outer.setPosition((w * CGFloat(f[0])).rounded(), ofDividerAt: 0)
            outer.setPosition((w * CGFloat(f[0] + f[1])).rounded() + t, ofDividerAt: 1)
            rightPanel.setPosition(rightPanel.bounds.height, ofDividerAt: 0)   // tools collapsed
            combo?.finishLayout()
            for p in panes { p.finishLayout() }
            return
        }
        if noSidebar { placeAllDividers(); for p in panes { p.finishLayout() }; return }
        let sw = CGFloat(UserDefaults.standard.double(forKey: Prefs.Key.sidebarWidth))
        lastSidebarWidth = sw >= 120 ? sw : 190
        if UserDefaults.standard.bool(forKey: "sidebarCollapsed") {
            outer.setPosition(0, ofDividerAt: 0)
        } else {
            outer.setPosition(lastSidebarWidth, ofDividerAt: 0)
        }
        placeAllDividers()
        for p in panes { p.finishLayout() }
    }

    private func observe() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .findThemeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyTheme()
        })
        observers.append(nc.addObserver(forName: .findFinishChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyFinish()
        })
        observers.append(nc.addObserver(forName: .findVolumesChanged, object: nil, queue: .main) { [weak self] _ in
            guard let s = self else { return }
            s.sidebar.rebuild(currentPath: s.currentPath)
        })
    }

    /// 0.16: Depth / Glow / Glass / Dim changed - glass on or off, then everything redrawn.
    func applyFinish() {
        let tm = ThemeManager.shared
        sidebarGlass?.apply(base: tm.sidebar)
        sidebar.applyFinish()
        for p in panes { p.applyContentGlass() }
        inspector.applyFinish()
        func redraw(_ v: NSView) {
            v.needsDisplay = true
            for s in v.subviews { redraw(s) }
        }
        if let c = window?.contentView { redraw(c) }
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        window?.appearance = tm.appearance
        window?.backgroundColor = tm.sidebar
        outer.dividerTint = tm.separator
        outer.needsDisplay = true
        for sv in splitViews { sv.dividerTint = tm.separator; sv.needsDisplay = true }
        sidebarPane.fillColor = tm.sidebar
        sidebarGlass?.apply(base: tm.sidebar)
        workArea.fillColor = tm.background
        sidebar.applyTheme()
        inspector.applyTheme()
        combo?.applyTheme()
        rightPanel.dividerTint = tm.separator
        rightPanel.needsDisplay = true
        toolsArea.fillColor = tm.sidebar
        FastPreview.shared.applyTheme()
    }

    // MARK: Sidebar (collapse by dragging, or Option-Cmd-S)

    var sidebarCollapsed: Bool { return noSidebar || outer.isSubviewCollapsed(sidebarPane) || sidebarPane.frame.width < 1 }

    @objc func toggleSidebar(_ sender: Any?) {
        if noSidebar { NSSound.beep(); return }
        if sidebarCollapsed {
            outer.setPosition(lastSidebarWidth, ofDividerAt: 0)
            UserDefaults.standard.set(false, forKey: "sidebarCollapsed")
        } else {
            lastSidebarWidth = max(120, sidebarPane.frame.width)
            outer.setPosition(0, ofDividerAt: 0)
            UserDefaults.standard.set(true, forKey: "sidebarCollapsed")
        }
        for p in panes { p.finishLayout() }
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        if isCombo { return splitView === rightPanel && subview === toolsArea }
        return splitView === outer && subview === sidebarPane
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if isCombo && splitView === outer {
            return dividerIndex == 0 ? 120 : outer.subviews[0].frame.maxX + outer.dividerThickness + 320
        }
        if splitView === rightPanel { return 120 }
        if splitView === outer { return 120 }
        // alpha.76 (user): stacked panes are resized by their dividers too, like side-by-side ones.
        // Pane dividers (alpha.101: any split of the tree): keep what is before the divider at its minimum size.
        guard dividerIndex < splitView.subviews.count else { return proposedMinimumPosition }
        let before = splitView.subviews[dividerIndex]
        let start = splitView.isVertical ? before.frame.minX : before.frame.minY
        return start + minExtent(before, vertical: splitView.isVertical)
    }

    /// PhotoLab (from PhotoLab 2): the sidebar divider snaps to 160 px within 10 px of it.
    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if splitView === outer && !noSidebar && proposedPosition > 1 && abs(proposedPosition - 160) <= 10 { return 160 }
        return proposedPosition
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if isCombo && splitView === outer {
            return dividerIndex == 0 ? outer.subviews[2].frame.minX - outer.dividerThickness * 2 - 320 : outer.bounds.width - 180
        }
        if splitView === rightPanel { return splitView.bounds.height }
        if splitView === outer {
            if splitView.bounds.width < 600 { return max(120, proposedMaximumPosition) }
            return min(420, splitView.bounds.width - 300)
        }
        guard dividerIndex + 1 < splitView.subviews.count else { return proposedMaximumPosition }
        let after = splitView.subviews[dividerIndex + 1]
        let end = splitView.isVertical ? after.frame.maxX : after.frame.maxY
        return end - minExtent(after, vertical: splitView.isVertical)
    }

    /// alpha.75 (user): with the sidebar collapsed its divider sits on the window's left edge and took the
    /// mouse there, so the window could not be resized from that edge. Collapsed, the divider's grab area
    /// starts a few points in from the edge: the edge itself resizes the window, just inside it opens the sidebar.
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        if isCombo { return proposedEffectiveRect }
        guard splitView === outer, dividerIndex == 0, sidebarCollapsed else { return proposedEffectiveRect }
        if noSidebar { return .zero }       // no sidebar to open there
        return NSRect(x: 5, y: proposedEffectiveRect.minY, width: 4, height: proposedEffectiveRect.height)
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        if splitView === outer { return view !== sidebarPane }
        return true
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard let sv = notification.object as? NSSplitView else { return }
        // alpha.80: the combo window's column widths, as parts of the window, when the user drags a divider.
        if isCombo && sv === outer && outer.subviews.count == 3 && NSEvent.pressedMouseButtons & 1 != 0 {
            let w = Double(outer.bounds.width - 2 * outer.dividerThickness)
            if w > 300 { Prefs.comboFractions = outer.subviews.map { Double($0.frame.width) / w } }
        }
        if sv === outer && !noSidebar {
            let w = sidebarPane.frame.width
            if w >= 120 {
                lastSidebarWidth = w
                UserDefaults.standard.set(Double(w), forKey: Prefs.Key.sidebarWidth)
                UserDefaults.standard.set(false, forKey: "sidebarCollapsed")
            } else if w < 1 {
                UserDefaults.standard.set(true, forKey: "sidebarCollapsed")
            }
        }
        for p in panes { p.list.fitColumns() }
    }

    /// The least room a pane or a split of panes needs along one direction (widths: side by side).
    private func minExtent(_ v: NSView, vertical: Bool) -> CGFloat {
        if let p = panes.first(where: { $0.view === v }) { return vertical ? p.minimumWidth : BrowserWindowController.minPaneHeight }
        guard let sv = v as? NSSplitView else { return 0 }
        let kids = sv.subviews.map { minExtent($0, vertical: vertical) }
        if sv.isVertical == vertical { return kids.reduce(0, +) + sv.dividerThickness * CGFloat(max(0, kids.count - 1)) }
        return kids.max() ?? 0
    }

    static let minPaneHeight: CGFloat = 240

    // MARK: Panes

    /// Focus a pane: the inspector, sidebar highlight and window title follow it.
    func focus(_ p: BrowserPane) {
        if focusedPane === p { return }
        focusedPane = p
        for q in panes { q.setFocused(q === p) }
        paneChangedFolder(p)
        paneTitleChanged(p)
        updateInspector()
        ElvisTools.shared.paneFocused(p)      // alpha.139
    }

    func paneChangedFolder(_ p: BrowserPane) {
        guard p === focusedPane else { return }
        sidebar.rebuild(currentPath: p.currentPath)
    }

    func paneTitleChanged(_ p: BrowserPane) {
        guard p === focusedPane else { return }
        window?.title = p.list.resultsMode ? (window?.title ?? p.folderTitle) : p.folderTitle
    }

    // MARK: The pane tree (alpha.101, docs/LAYOUT.md 4)

    private func makePane(_ path: String) -> BrowserPane {
        let p = BrowserPane(path: path, host: self)
        p.layoutID = nextPaneID
        nextPaneID += 1
        byID[p.layoutID] = p
        return p
    }

    /// The split views made again from `layout`: the panes in reading order, their sizes from the tree's
    /// fractions. `grow`: the window grows (within its screen) if the panes can't fit at their minimum.
    private func applyLayout(grow: Bool) {
        let keep = window?.firstResponder as? NSView
        let old = panes
        panes = layout.leaves.compactMap { byID[$0] }
        for p in old { p.view.removeFromSuperview() }
        for sv in splitViews { sv.delegate = nil; sv.removeFromSuperview() }
        splitViews = []
        rootView?.removeFromSuperview()
        let root = buildView(layout)
        root.frame = paneArea.bounds
        root.autoresizingMask = [.width, .height]
        paneArea.addSubview(root)
        rootView = root
        if grow { growWindowIfNeeded() }
        window?.contentView?.layoutSubtreeIfNeeded()
        root.frame = paneArea.bounds
        placeDividers(layout, root)
        for q in panes { q.panesChanged(); q.list.fitColumns(); q.refreshGridLayout() }
        updateMinSize()
        if let k = keep, let w = window, k.window === w { w.makeFirstResponder(k) }
    }

    private func buildView(_ n: PaneLayout) -> NSView {
        if let id = n.pane { return byID[id]?.view ?? NSView() }
        let sv = ThemedSplitView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        sv.isVertical = n.vertical
        sv.dividerStyle = .thin
        sv.dividerTint = ThemeManager.shared.separator
        for c in n.children { sv.addSubview(buildView(c)) }
        sv.delegate = self
        splitViews.append(sv)
        return sv
    }

    /// Each split's dividers where the tree's fractions put them (outermost first: inner splits get their
    /// size from it).
    private func placeDividers(_ n: PaneLayout, _ v: NSView) {
        guard !n.isLeaf, let sv = v as? NSSplitView, sv.subviews.count == n.children.count, n.fractions.count == n.children.count else { return }
        sv.adjustSubviews()
        let t = sv.dividerThickness
        let k = n.children.count
        let total = (sv.isVertical ? sv.bounds.width : sv.bounds.height) - t * CGFloat(k - 1)
        var pos: CGFloat = 0
        for i in 0..<(k - 1) {
            pos += (total * CGFloat(n.fractions[i])).rounded()
            sv.setPosition(pos, ofDividerAt: i)
            pos += t
        }
        for (c, cv) in zip(n.children, sv.subviews) { placeDividers(c, cv) }
    }

    private func placeAllDividers() {
        guard let r = rootView else { return }
        r.frame = paneArea.bounds
        placeDividers(layout, r)
        for p in panes { p.list.fitColumns(); p.refreshGridLayout() }
    }

    /// The sizes the user gave the panes (by dragging dividers or resizing the window) into the tree, before
    /// it changes or is saved.
    private func syncFractions() {
        guard let r = rootView else { return }
        layout = readFractions(layout, r)
    }

    private func readFractions(_ n: PaneLayout, _ v: NSView) -> PaneLayout {
        guard !n.isLeaf, let sv = v as? NSSplitView, sv.subviews.count == n.children.count else { return n }
        var m = n
        let sizes = sv.subviews.map { Double(sv.isVertical ? $0.frame.width : $0.frame.height) }
        let total = sizes.reduce(0, +)
        if total > 10 && sizes.allSatisfy({ $0 > 0 }) { m.fractions = sizes.map { $0 / total } }
        m.children = zip(n.children, sv.subviews).map { readFractions($0.0, $0.1) }
        return m
    }

    /// The least size the whole tree needs.
    private func minSize(_ n: PaneLayout) -> NSSize {
        if let id = n.pane { return NSSize(width: byID[id]?.minimumWidth ?? 360, height: BrowserWindowController.minPaneHeight) }
        let kids = n.children.map { minSize($0) }
        let gaps = CGFloat(max(0, kids.count - 1))   // thin dividers: 1 point
        if n.vertical {
            return NSSize(width: kids.reduce(0) { $0 + $1.width } + gaps, height: kids.map { $0.height }.max() ?? 0)
        }
        return NSSize(width: kids.map { $0.width }.max() ?? 0, height: kids.reduce(0) { $0 + $1.height } + gaps)
    }

    private func growWindowIfNeeded() {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.contentView?.layoutSubtreeIfNeeded()
        let need = minSize(layout)
        let have = paneArea.frame.size
        let vis = screen.visibleFrame
        var f = w.frame
        if need.width > have.width + 0.5 {
            let newW = min(vis.width, f.width + need.width - have.width)
            f.origin.x = max(vis.minX, min(f.origin.x, vis.maxX - newW))
            f.size.width = newW
        }
        if need.height > have.height + 0.5 {
            let newH = min(vis.height, f.height + need.height - have.height)
            f.origin.y = max(vis.minY, f.maxY - newH)
            f.size.height = newH
        }
        if f != w.frame {
            w.setFrame(f, display: true)
            w.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// Open a new pane beside `after` (or the last pane) showing `path`: to its right, or under it when
    /// `stacked`; with `stacked` nil, the way the split holding `after` runs (right when it is alone).
    @discardableResult
    func addPane(path: String, after: BrowserPane? = nil, stacked: Bool? = nil) -> BrowserPane? {
        if panes.count >= BrowserWindowController.maxPanes {
            pane.showMessage("Up to \(BrowserWindowController.maxPanes) panes", "Close a pane (the circled x at its top right) to open another.", style: .informational)
            return nil
        }
        // alpha.122 (user): a kind of split turned off in Settings > General is never made; the other kind is
        // used instead, and with both off no pane is added.
        guard Prefs.allowSideBySide || Prefs.allowStacked else {
            pane.showMessage("Splitting panes is turned off", "Settings > General: Allow side-by-side panes / Allow stacked panes.", style: .informational)
            return nil
        }
        let target = after ?? panes.last
        var vertical = true
        if let st = stacked { vertical = !st } else if let t = target { vertical = layout.parentVertical(of: t.layoutID) ?? true }
        if !Prefs.splitAllowed(vertical: vertical) { vertical = !vertical }
        let p = makePane(path)
        syncFractions()
        if let t = target, layout.contains(t.layoutID) {
            layout.insert(p.layoutID, beside: t.layoutID, edge: vertical ? .right : .bottom)
        } else {
            layout.insertAtWindowEdge(p.layoutID, edge: vertical ? .right : .bottom)
        }
        applyLayout(grow: true)
        focus(p)
        window?.makeFirstResponder(p.focusView)
        App.log.info("Pane opened (\(panes.count) panes, \(vertical ? "right" : "below")): \(path)")
        return p
    }

    func closePane(_ p: BrowserPane) {
        guard panes.count > 1, let i = panes.firstIndex(where: { $0 === p }) else { return }
        syncFractions()
        layout.remove(p.layoutID)
        byID[p.layoutID] = nil
        p.teardown()
        p.view.removeFromSuperview()
        applyLayout(grow: false)
        let next = panes[min(i, panes.count - 1)]
        focusedPane = nil
        focus(next)
        window?.makeFirstResponder(next.focusView)
        App.log.info("Pane closed (\(panes.count) left)")
    }

    // MARK: Drag and dock (alpha.101, docs/LAYOUT.md 5)

    /// What would take a drop at screen point `m`: the title bar or a pane's bar (join as tabs), the pane
    /// area's outer edges (a new pane along that side), or the outer part of a pane (beside it). With the
    /// rectangle to light up (screen coordinates) and what letting go does. nil: nothing here.
    func dockTarget(at m: NSPoint) -> (target: DockTarget, rect: NSRect, label: String)? {
        guard let w = window, !isCombo else { return nil }
        let wp = w.convertFromScreen(NSRect(origin: m, size: .zero)).origin
        func toScreen(_ v: NSView, _ r: NSRect) -> NSRect { return w.convertToScreen(v.convert(r, to: nil)) }
        let paneFrames = panes.map { ($0, $0.view.convert($0.view.bounds, to: nil)) }
        // The title bar: the tabs of the pane under the pointer (the top one).
        if wp.y > w.contentLayoutRect.maxY {
            let under = paneFrames.filter { wp.x >= $0.1.minX && wp.x <= $0.1.maxX }.max { $0.1.maxY < $1.1.maxY }
            guard let p = under?.0 else { return nil }
            return (.tabs(p, nil), toScreen(p.view, p.barRect), "Let go to add as tabs")
        }
        let area = paneArea.convert(paneArea.bounds, to: nil)
        guard area.contains(wp) else { return nil }
        // The pane area's outer edges: a pane along that whole side (a third of it).
        let band: CGFloat = 12
        let sides: [(PaneLayout.Edge, CGFloat)] = [(.left, wp.x - area.minX), (.right, area.maxX - wp.x),
                                                  (.bottom, wp.y - area.minY), (.top, area.maxY - wp.y)]
        // alpha.122 (user): an edge whose split is turned off in Settings > General takes no drop and isn't lit.
        if panes.count > 0, let near = sides.filter({ $0.1 < band && Prefs.splitAllowed(vertical: $0.0.vertical) }).min(by: { $0.1 < $1.1 }) {
            var r = area
            switch near.0 {
            case .left: r.size.width = area.width / 3
            case .right: r.origin.x = area.maxX - area.width / 3; r.size.width = area.width / 3
            case .bottom: r.size.height = area.height / 3
            case .top: r.origin.y = area.maxY - area.height / 3; r.size.height = area.height / 3
            }
            return (.windowEdge(self, near.0), w.convertToScreen(r), "Let go: a new pane along this side of the window")
        }
        for (p, f) in paneFrames where f.contains(wp) {
            let bar = p.view.convert(p.barRect, to: nil)
            if bar.contains(wp) {
                return (.tabs(p, p.tabGap(atWindowPoint: wp)), w.convertToScreen(bar), "Let go to add as tabs")
            }
            // Below the bar: the nearest side, within the outer 30 % of the pane.
            let body = NSRect(x: f.minX, y: f.minY, width: f.width, height: max(1, bar.minY - f.minY))
            let rx = (wp.x - body.minX) / max(1, body.width), ry = (wp.y - body.minY) / max(1, body.height)
            let edges: [(PaneLayout.Edge, CGFloat)] = [(.left, rx), (.right, 1 - rx), (.bottom, ry), (.top, 1 - ry)]
            guard let e = edges.filter({ Prefs.splitAllowed(vertical: $0.0.vertical) }).min(by: { $0.1 < $1.1 }), e.1 < 0.3 else { return nil }
            var r = f
            switch e.0 {
            case .left: r.size.width = f.width / 2
            case .right: r.origin.x = f.midX; r.size.width = f.width / 2
            case .bottom: r.size.height = f.height / 2
            case .top: r.origin.y = f.midY; r.size.height = f.height / 2
            }
            return (.paneEdge(self, p, e.0), w.convertToScreen(r), "Let go: a new pane here")
        }
        return nil
    }

    /// These panes as cargo, with the part of the tree they make (numbered as the cargo).
    func cargoTree(of moving: [BrowserPane]) -> ([PaneCargo], PaneLayout) {
        syncFractions()
        var tree = layout
        for p in panes where !moving.contains(where: { $0 === p }) { tree.remove(p.layoutID) }
        let kept = tree.leaves.compactMap { id in moving.first { $0.layoutID == id } }
        var number: [Int: Int] = [:]
        for (i, p) in kept.enumerated() { number[p.layoutID] = i }
        return (kept.map { $0.cargo() }, tree.renumbered(number))
    }

    /// Panes from elsewhere, arranged as `tree` (numbered as `cargo`), beside pane `q` on edge `e` (no pane:
    /// along that side of the window). False (and a message) when the window would hold too many panes.
    @discardableResult
    func dropPanes(_ cargo: [PaneCargo], tree: PaneLayout, beside q: BrowserPane?, edge e: PaneLayout.Edge) -> Bool {
        guard !cargo.isEmpty, !isCombo else { NSSound.beep(); return false }
        if panes.count + cargo.count > BrowserWindowController.maxPanes {
            pane.showMessage("Up to \(BrowserWindowController.maxPanes) panes", "Close a pane here to dock more. Nothing was moved.", style: .informational)
            return false
        }
        syncFractions()
        var number: [Int: Int] = [:]
        var made: [BrowserPane] = []
        for (i, c) in cargo.enumerated() {
            let p = makePane(c.tabs[max(0, min(c.active, c.tabs.count - 1))])
            number[i] = p.layoutID
            made.append(p)
        }
        let node = tree.leaves.sorted() == Array(0..<cargo.count) ? tree.renumbered(number)
            : PaneLayout.flat(made.map { $0.layoutID }, stacked: !e.vertical)
        if let q = q, layout.contains(q.layoutID) {
            layout.insert(node: node, beside: q.layoutID, edge: e)
        } else {
            layout.insertAtWindowEdge(node: node, edge: e)
        }
        applyLayout(grow: true)
        for (p, c) in zip(made, cargo) { p.apply(c) }
        focus(made[0])
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(made[0].focusView)
        App.log.info("Docked: \(made.count) pane\(made.count == 1 ? "" : "s") at the \(e.rawValue) of " + (q == nil ? "the window" : "a pane"))
        return true
    }

    /// One of this window's panes moved to another place in it (beside `q`, or along a side of the window).
    func movePaneInside(_ p: BrowserPane, beside q: BrowserPane?, edge e: PaneLayout.Edge) {
        guard panes.count > 1, q !== p, layout.contains(p.layoutID) else { NSSound.beep(); return }
        syncFractions()
        layout.remove(p.layoutID)
        if let q = q, layout.contains(q.layoutID) {
            layout.insert(p.layoutID, beside: q.layoutID, edge: e)
        } else {
            layout.insertAtWindowEdge(p.layoutID, edge: e)
        }
        applyLayout(grow: true)
        focus(p)
        window?.makeFirstResponder(p.focusView)
        App.log.info("Pane moved to the \(e.rawValue) of " + (q == nil ? "the window" : "another pane"))
    }

    /// The panes after the window was resized (their split views follow by themselves).
    private func panesResized() {
        for p in panes { p.list.fitColumns(); p.refreshGridLayout() }
        updateMinSize()
    }

    /// Move a pane one place earlier (-1) or later (+1) in its split; the panes keep their sizes.
    func movePane(_ p: BrowserPane, by d: Int) {
        syncFractions()
        guard layout.move(p.layoutID, by: d) else { NSSound.beep(); return }
        applyLayout(grow: false)
        window?.makeFirstResponder(p.focusView)
    }

    /// Whether pane `p` can move earlier / later in its split (its arrow buttons).
    func canMove(_ p: BrowserPane) -> (earlier: Bool, later: Bool) {
        return layout.canMove(p.layoutID)
    }

    /// Window menu: the split holding the focused pane turned side by side or stacked, its panes made equal.
    @objc func arrangePanesSideBySide(_ sender: Any?) { arrangeFocusedSplit(vertical: true) }
    @objc func arrangePanesStacked(_ sender: Any?) { arrangeFocusedSplit(vertical: false) }

    private func arrangeFocusedSplit(vertical v: Bool) {
        guard Prefs.splitAllowed(vertical: v) else { NSSound.beep(); return }   // alpha.122: that kind is off
        guard let f = focusedPane ?? panes.first else { return }
        syncFractions()
        guard layout.arrange(around: f.layoutID, vertical: v) else { NSSound.beep(); return }
        applyLayout(grow: true)
        App.log.info("Panes arranged " + (v ? "side by side" : "stacked") + " around the focused pane")
    }

    private func updateMinSize() {
        guard let w = window else { return }
        let side = sidebarCollapsed ? 0 : sidebarPane.frame.width
        let insp = inspector.view.isHidden ? 0 : InspectorController.width
        let tools = toolsWidth?.constant ?? 0
        let m = minSize(layout)
        w.minSize = NSSize(width: max(520, side + insp + tools + m.width), height: max(300, m.height))
    }

    /// The pane after `p` (wrapping), for Tab and F5 / F6.
    func pane(after p: BrowserPane) -> BrowserPane? {
        guard panes.count > 1, let i = panes.index(where: { $0 === p }) else { return nil }
        return panes[(i + 1) % panes.count]
    }

    // MARK: Inspector

    var inspectorShown: Bool { return !inspector.view.isHidden }

    func updateInspector() {
        guard inspectorShown, let p = focusedPane else { return }
        inspector.show(entries: p.list.selectedRowEntries(), folder: p.currentPath)   // a set: its representative
    }

    /// Show/hide the inspector. Showing it widens the window (the panes keep their size) as far as the
    /// screen allows; hiding it gives the width back.
    @objc func toggleInspector(_ sender: Any?) {
        if isCombo { NSSound.beep(); return }      // the combo window's inspector is a column of its own
        guard let w = window else { return }
        let show = inspector.view.isHidden
        Prefs.showInspector = show
        var f = w.frame
        let iw = InspectorController.width
        if let vis = (w.screen ?? NSScreen.main)?.visibleFrame {
            if show {
                let grow = min(iw, max(0, vis.width - f.width))
                f.size.width += grow
                if f.maxX > vis.maxX { f.origin.x = max(vis.minX, vis.maxX - f.width) }
            } else {
                f.size.width = max(w.minSize.width, f.width - iw)
            }
        }
        inspector.view.isHidden = !show
        inspectorWidth.constant = show ? iw : 0
        w.setFrame(f, display: true)
        w.contentView?.layoutSubtreeIfNeeded()
        panesResized()
        if show { updateInspector() } else { inspector.clear() }
        Log.shared?.info("Inspector \(show ? "shown" : "hidden")")
    }

    // MARK: Elvis Tools docked (alpha.139)

    /// Whether this window can hold the Elvis Tools panel (the combo window has no room for it).
    var canDockElvisTools: Bool { return !isCombo && toolsWidth != nil }

    /// Put `panel` in this window's dock (nil takes it out). Like the inspector, the window grows by the panel's
    /// width as far as the screen allows, so the panes keep their size; taking it out gives the width back.
    func dockElvisTools(_ panel: NSView?, width: CGFloat) {
        guard canDockElvisTools, let tw = toolsWidth, let w = window else { return }
        for v in toolsDock.subviews where v !== panel { v.removeFromSuperview() }
        if let p = panel, p.superview !== toolsDock {
            p.removeFromSuperview()
            toolsDock.addSubview(p)
            p.translatesAutoresizingMaskIntoConstraints = false
            p.pinEdges(to: toolsDock)
        }
        let new = panel == nil ? 0 : width
        let delta = new - tw.constant
        var f = w.frame
        if let vis = (w.screen ?? NSScreen.main)?.visibleFrame, delta != 0 {
            if delta > 0 {
                f.size.width += min(delta, max(0, vis.width - f.width))
                if f.maxX > vis.maxX { f.origin.x = max(vis.minX, vis.maxX - f.width) }
            } else {
                f.size.width = max(520, f.width + delta)
            }
        }
        tw.constant = new
        updateMinSize()
        w.setFrame(f, display: true)
        w.contentView?.layoutSubtreeIfNeeded()
        panesResized()
    }

    /// The docked panel dragged wider or narrower (the window keeps its size; the panes give or take).
    func setElvisToolsWidth(_ width: CGFloat) {
        guard let tw = toolsWidth, tw.constant > 0 else { return }
        let most = max(ElvisToolsPanel.minWidth, workArea.bounds.width - 240)
        tw.constant = min(width, most)
        updateMinSize()
        workArea.layoutSubtreeIfNeeded()
        panesResized()
    }

    var elvisToolsWidth: CGFloat { return toolsWidth?.constant ?? 0 }

    // MARK: Reopening (0.13)

    /// Everything about this window that is put back at the next start (not the display or desktop:
    /// the app delegate adds those).
    func savedState() -> SavedWindow? {
        // Contact sheet windows keep only their size; alpha.81 (user): combo windows are reopened.
        guard let w = window, !isFloatingSheet else { return nil }
        syncFractions()
        // alpha.101: the tree, its panes numbered 0, 1, 2 ... in reading order (the order of `panes`); each
        // pane's size along its split stays in SavedPane for older PhotoLabs.
        var number: [Int: Int] = [:]
        for (i, p) in panes.enumerated() { number[p.layoutID] = i }
        let ps = panes.map { p -> SavedPane in
            let vertical = layout.parentVertical(of: p.layoutID) ?? true
            return p.savedState(size: Double(vertical ? p.view.frame.width : p.view.frame.height))
        }
        let f = w.frame
        return SavedWindow(frame: [Double(f.origin.x), Double(f.origin.y), Double(f.width), Double(f.height)],
                           display: nil, displayFrame: nil, space: nil,
                           sidebarCollapsed: sidebarCollapsed, sidebarWidth: Double(sidebarCollapsed ? lastSidebarWidth : sidebarPane.frame.width),
                           inspector: inspectorShown, stacked: preferStacked, panes: ps,
                           focused: panes.index(where: { $0 === focusedPane }) ?? 0, minimized: w.isMiniaturized, shares: nil,
                           combo: isCombo ? true : nil, layout: isCombo ? nil : layout.renumbered(number))
    }

    /// Show or hide the Info panel without changing the window size (used when reopening: the saved
    /// window size already includes it).
    func setInspectorShown(_ show: Bool) {
        guard !isCombo, show != inspectorShown else { return }
        inspector.view.isHidden = !show
        inspectorWidth.constant = show ? InspectorController.width : 0
        window?.contentView?.layoutSubtreeIfNeeded()
        if show { updateInspector() } else { inspector.clear() }
    }

    /// Put back panes, tabs, view modes, sidebar, Info panel and pane sizes. The window already has its
    /// frame and its first pane (showing `paths(0)`'s active folder). `paths(i)` gives pane i's usable folders.
    func restore(_ s: SavedWindow, paths: (Int) -> [String]) {
        // alpha.81: a combo window - its tabs (with Subfolders); its columns keep their own remembered sizes.
        if isCombo {
            guard let sp = s.panes.first else { return }
            let ps = paths(0)
            guard !ps.isEmpty else { return }
            pane.restoreTabs(ps, active: max(0, min(sp.active, ps.count - 1)))
            if sp.tabs.count == ps.count { pane.restoreRecursive(sp.tabs.map { $0.recursive == true }) }
            return
        }
        setInspectorShown(s.inspector)
        // Sidebar
        if s.sidebarCollapsed {
            if s.sidebarWidth >= 120 { lastSidebarWidth = CGFloat(s.sidebarWidth) }
            outer.setPosition(0, ofDividerAt: 0)
        } else {
            let sw = CGFloat(min(420, max(120, s.sidebarWidth)))
            lastSidebarWidth = sw
            outer.setPosition(sw, ofDividerAt: 0)
        }
        // Panes and tabs. alpha.101: first every pane, then the tree (the saved one, or for windows saved
        // before it one row / column with the saved sizes), then each pane's tabs and view.
        let count = min(s.panes.count, BrowserWindowController.maxPanes)
        var made: [Int: BrowserPane] = [:]           // saved number -> pane
        var usable: [Int: [String]] = [:]
        made[0] = panes[0]                              // the window's first pane stays, whatever happens
        for i in 0..<count {
            let ps = paths(i)
            guard !ps.isEmpty else { continue }
            let a = max(0, min(s.panes[i].active, ps.count - 1))
            if i > 0 { made[i] = makePane(ps[a]) }
            usable[i] = ps
        }
        let numbers = made.keys.sorted()
        if let saved = s.layout, saved.leaves.sorted() == numbers {
            layout = saved.renumbered(made.mapValues { $0.layoutID })
            layout.tidy()
        } else {
            layout = PaneLayout.flat(numbers.compactMap { made[$0]?.layoutID }, stacked: s.stacked,
                                     sizes: numbers.map { $0 < s.panes.count ? s.panes[$0].size : 0 })
        }
        applyLayout(grow: false)
        for i in numbers {
            guard let p = made[i], let ps = usable[i] else { continue }
            let sp = s.panes[i]
            p.restoreTabs(ps, active: max(0, min(sp.active, ps.count - 1)))
            p.restoreViewMode(sp.viewMode)
            // alpha.100: a docked Contact Sheet's tabs get their Subfolders back.
            if sp.tabs.count == ps.count { p.restoreRecursive(sp.tabs.map { $0.recursive == true }) }   // alpha.105: every pane
        }
        let f = max(0, min(s.focused, panes.count - 1))
        focus(panes[f])
        window?.makeFirstResponder(panes[f].focusView)
        for p in panes { p.finishLayout() }
    }

    // MARK: Sidebar delegate

    func sidebarNavigate(_ path: String) {
        // Option-click: open in a new pane. Deferred so the sidebar finishes its own selection change first.
        let newPane = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        let newWindow = BrowserPane.commandClick   // 0.17.7: Cmd-click = a new window, as in Finder
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            if newWindow {
                s.sidebar.sync(to: s.pane.currentPath)   // this window keeps showing where it was
                if FTPFavorite.isFavorite(path) {
                    s.pane.openFTPFavoriteInNewWindow(path)
                } else {
                    s.pane.openInNewWindow(path)
                }
                return
            }
            if FTPFavorite.isFavorite(path) {
                // A folder on an FTP server: in this pane, or (Option) in a new pane next to it.
                let target = newPane ? s.addPane(path: s.pane.currentPath, after: s.focusedPane) : s.pane
                target?.openFTPFavorite(path)
                return
            }
            if newPane {
                s.addPane(path: path, after: s.focusedPane)
            } else {
                s.pane.navigate(to: path)
                s.window?.makeFirstResponder(s.pane.focusView)
            }
        }
    }

    func sidebarOpenInNewTab(_ path: String) {
        if FTPFavorite.isFavorite(path) { pane.openFTPFavorite(path); return }
        pane.newTab(path: path)
    }

    func sidebarEject(_ path: String) {
        (NSApp.delegate as? AppDelegate)?.ejectVolume(path)
    }

    func sidebarOpenServer(_ server: SavedServer) {
        // Cmd-click (0.17.7): in a new window.
        if BrowserPane.commandClick {
            let c = (NSApp.delegate as? AppDelegate)?.newWindow(path: pane.currentPath)
            sidebar.sync(to: pane.currentPath)
            c?.pane.openSavedServer(server)
            return
        }
        // Option-click: in a new pane (any number of FTP or share panes side by side).
        if let e = NSApp.currentEvent, e.modifierFlags.contains(.option),
            let p = addPane(path: pane.currentPath, after: pane) {
            p.openSavedServer(server)
            return
        }
        pane.openSavedServer(server)
    }

    func sidebarOpenServerInNewPane(_ server: SavedServer) {
        if let p = addPane(path: pane.currentPath, after: pane) { p.openSavedServer(server) }
    }

    func sidebarDrop(_ paths: [String], into dest: String, move: Bool) {
        pane.dropFiles(paths, into: dest, move: move)
    }

    func leaveVolume(_ root: String) {
        for p in panes { p.leaveVolume(root) }
    }

    func shareUnmounted(_ root: String, wasNetwork: Bool) {
        for p in panes { p.shareUnmounted(root, wasNetwork: wasNetwork) }
    }

    func shareMounted(_ root: String) {
        for p in panes { p.shareMounted(root) }
    }

    // MARK: Menu commands go to the focused pane when the keyboard is elsewhere (e.g. the sidebar)

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let p = focusedPane, p.responds(to: action) { return p }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    // MARK: Window delegate

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        return undoStack
    }

    func windowDidResize(_ notification: Notification) {
        panesResized()
    }

    /// 1.0.0-alpha.24: dragging this window over another one's top bar docks it there as panes.
    func windowWillMove(_ notification: Notification) {
        WindowDocking.shared.dragBegan(self)
    }

    func windowDidMove(_ notification: Notification) {
        if isFloatingSheet { saveContactSheetFrame(); return }
        (NSApp.delegate as? AppDelegate)?.saveWindowsSoon()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if isFloatingSheet { saveContactSheetFrame(); return }
        (NSApp.delegate as? AppDelegate)?.saveWindowsSoon()
    }

    // MARK: PhotoLab contact sheet window geometry (80% of the screen, centred, until moved or sized)

    static let contactSheetFrameKey = "contactSheetFrame"
    static let comboFrameKey = "comboWindowFrame"

    private func saveContactSheetFrame() {
        guard let f = window?.frame else { return }
        UserDefaults.standard.set(NSStringFromRect(f), forKey: isCombo ? BrowserWindowController.comboFrameKey : BrowserWindowController.contactSheetFrameKey)
    }

    static func contactSheetFrame(key: String = contactSheetFrameKey) -> NSRect {
        if let s = UserDefaults.standard.string(forKey: key) {
            let r = NSRectFromString(s)
            if r.width >= 400 && r.height >= 300 && NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) { return r }
        }
        let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let w = (v.width * 0.8).rounded(), h = (v.height * 0.8).rounded()
        return NSRect(x: v.minX + (v.width - w) / 2, y: v.minY + (v.height - h) / 2, width: w, height: h)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        noteActive()
        sidebar.rebuild(currentPath: currentPath)
    }

    /// alpha.100: when this window was last the active one (a running count; larger = more recent). Floating
    /// contact sheets use it to pick the one that takes the next folder (SheetRouting.floatingTarget).
    private(set) var lastActive: Double = 0
    private static var activeCount: Double = 0

    func noteActive() {
        BrowserWindowController.activeCount += 1
        lastActive = BrowserWindowController.activeCount
    }

    /// alpha.100 (docs/LAYOUT.md 3): the docked Contact Sheet of this window that takes "Open in Contact Sheet"
    /// from pane `src` - nearest on its right first (SheetRouting.dockedTarget). nil: none docked here.
    func dockedSheet(for src: BrowserPane) -> BrowserPane? {
        guard !isCombo else { return nil }
        let sheets = panes.filter { $0 !== src && $0.isContactSheet }
        guard !sheets.isEmpty, let content = window?.contentView else { return sheets.first }
        func box(_ p: BrowserPane) -> SheetRouting.Box {
            let r = p.view.convert(p.view.bounds, to: content)
            return SheetRouting.Box(x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height))
        }
        guard let i = SheetRouting.dockedTarget(source: box(src), sheets: sheets.map { box($0) }) else { return nil }
        return sheets[i]
    }

    /// alpha.109 (user): the Contact Sheet's Include choices are remembered; with several windows, the one
    /// closed last wins (at Quit: the front window).
    func rememberInclude() {
        guard let p = panes.first(where: { $0.isContactSheet }) else { return }
        UserDefaults.standard.set(p.include.stored, forKey: "contactSheetInclude")
    }

    func windowWillClose(_ notification: Notification) {
        rememberInclude()
        for p in panes { p.teardown() }
        combo?.teardown()
        rightPanel.delegate = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        sidebar.table.delegate = nil
        sidebar.table.dataSource = nil
        outer.delegate = nil
        for sv in splitViews { sv.delegate = nil }
        window?.delegate = nil
        DispatchQueue.main.async {
            self.onClose?(self)
        }
    }
}

/// Split view with a theme-colored divider.
final class ThemedSplitView: NSSplitView {
    var dividerTint: NSColor = .gray

    override var dividerColor: NSColor {
        return dividerTint
    }
}
