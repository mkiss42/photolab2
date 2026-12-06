// WindowDocking.swift
// Drag and dock (alpha.101, user, docs/LAYOUT.md 5; first version alpha.24). One set of drop targets for
// everything that can be dragged:
// - a window by its title bar (an ordinary window or a floating Contact Sheet),
// - a docked pane by its bar (where there is no control),
// - a single tab.
// Targets in a PhotoLab window (not the combo window): the edges of every pane and of the window's pane
// area (a new pane there), a pane's bar or the window's title bar (join as tabs), and a whole floating
// Contact Sheet (its tabs). Dropped outside every window, a pane or a tab comes out on its own: a Contact
// Sheet as a floating sheet, anything else as a new window.
//
// How: a window drag is the system's own (the app stays free), so a timer follows the pointer while the
// button is down, and a target must be held for a moment (windows passing over each other do nothing).
// Pane and tab drags are tracked here (an event loop until the button comes up) and light their target
// at once; Esc cancels them.

import AppKit

/// What a pane (or one of its tabs) carries to another place.
struct PaneCargo {
    var tabs: [String]
    var recursive: [Bool]
    var active: Int
    /// "list" or "photo" (the Contact Sheet; alpha.106).
    var mode: String
}

enum DockSource {
    case window(BrowserWindowController)
    case pane(BrowserPane)
    case tab(BrowserPane, Int)
}

enum DockTarget {
    case paneEdge(BrowserWindowController, BrowserPane, PaneLayout.Edge)
    case windowEdge(BrowserWindowController, PaneLayout.Edge)
    /// Join this pane as tabs, at a gap of its tab bar (nil: after its front tab).
    case tabs(BrowserPane, Int?)
    /// A floating Contact Sheet window: its tabs.
    case sheet(BrowserWindowController)
}

final class WindowDocking {
    static let shared = WindowDocking()

    private var timer: Timer?
    private weak var source: BrowserWindowController?
    private var current: (target: DockTarget, rect: NSRect, label: String)?
    private var hoverKey = ""
    private var hoverSince: Date?
    private var overlay: NSPanel?
    private var ghost: NSPanel?
    private var armed = false
    /// How long the pointer must stay on a target before letting go of a WINDOW docks it.
    private let hold: TimeInterval = 0.35

    // MARK: Window drags (the system moves the window; we follow the pointer)

    func dragBegan(_ c: BrowserWindowController) {
        // alpha.122 (user): Settings > General > Dock windows dragged onto another window (on by default).
        // Off: a window dragged by its title bar only moves; panes and tabs can still be dragged.
        guard Prefs.windowDocking else { return }
        guard !c.isCombo, c.panes.contains(where: { !$0.hasFTPTab }) else { return }
        stop()
        source = c
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        hideOverlay()
        current = nil
        hoverKey = ""
        hoverSince = nil
        armed = false
    }

    private func tick() {
        guard let src = source, let sw = src.window, sw.isVisible else { stop(); return }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            let s = source, t = armed ? current?.target : nil
            stop()
            source = nil
            if let s = s, let t = t { WindowDocking.drop(.window(s), on: t, at: NSEvent.mouseLocation) }
            return
        }
        let found = target(at: NSEvent.mouseLocation, for: .window(src), skipping: sw)
        let key = found.map { describe($0.target) } ?? ""
        if key != hoverKey {
            hoverKey = key
            current = found
            hoverSince = found == nil ? nil : Date()
            armed = false
            hideOverlay()
            return
        }
        current = found
        if let f = found, !armed, let since = hoverSince, Date().timeIntervalSince(since) >= hold {
            armed = true
            showOverlay(f.rect, f.label, on: f.target)
        }
    }

    // MARK: Pane and tab drags (tracked here until the button comes up)

    func track(_ s: DockSource, title: String) {
        stop()
        showGhost(title, at: NSEvent.mouseLocation)
        var found: (target: DockTarget, rect: NSRect, label: String)?
        var key = ""
        var cancelled = false
        while true {
            guard let e = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown], until: .distantFuture,
                                          inMode: .eventTracking, dequeue: true) else { continue }
            if e.type == .keyDown {
                if e.keyCode == 53 { cancelled = true; break }   // Esc
                continue
            }
            let m = NSEvent.mouseLocation
            moveGhost(to: m)
            if e.type == .leftMouseUp { break }
            let f = target(at: m, for: s, skipping: nil)
            let k = f.map { describe($0.target) } ?? ""
            if k != key {
                key = k
                found = f
                if let f = f { showOverlay(f.rect, f.label, on: f.target) } else { hideOverlay() }
            }
        }
        hideOverlay()
        hideGhost()
        if cancelled { App.log.info("Dock drag cancelled (Esc)"); return }
        let m = NSEvent.mouseLocation
        if let t = found?.target {
            WindowDocking.drop(s, on: t, at: m)
        } else if !pointIsOverAWindow(m) {
            WindowDocking.undock(s, at: m)
        }
    }

    private func pointIsOverAWindow(_ m: NSPoint) -> Bool {
        return NSApp.orderedWindows.contains { $0.isVisible && !$0.isMiniaturized && $0 !== ghost && $0 !== overlay && $0.frame.contains(m) }
    }

    // MARK: Targets

    /// The frontmost PhotoLab window under the pointer decides (not the one being dragged).
    private func target(at m: NSPoint, for s: DockSource, skipping skip: NSWindow?) -> (target: DockTarget, rect: NSRect, label: String)? {
        for w in NSApp.orderedWindows where w !== skip && w !== overlay && w !== ghost && w.isVisible && !w.isMiniaturized {
            guard w.frame.contains(m) else { continue }
            guard let c = w.windowController as? BrowserWindowController, !c.isCombo else { return nil }
            // alpha.106: a floating Contact Sheet is an ordinary window - its edges and bars take drops as any.
            guard let f = c.dockTarget(at: m) else { return nil }
            return WindowDocking.sensible(f.target, for: s) ? f : nil
        }
        return nil
    }

    /// Drops that would change nothing are not offered.
    private static func sensible(_ t: DockTarget, for s: DockSource) -> Bool {
        switch (s, t) {
        case (.pane(let p), .paneEdge(_, let q, _)):
            return q !== p
        case (.pane(let p), .windowEdge(let c, _)):
            return p.host !== c || c.panes.count > 1
        case (.pane(let p), .tabs(let q, _)):
            return q !== p
        case (.tab(let p, _), .paneEdge(_, let q, _)):
            return q !== p || p.tabs.count > 1
        case (.tab(let p, _), .windowEdge(let c, _)):
            return p.host !== c || c.panes.count > 1 || p.tabs.count > 1
        default:
            return true
        }
    }

    private func describe(_ t: DockTarget) -> String {
        switch t {
        case .paneEdge(_, let p, let e): return "pane \(ObjectIdentifier(p).hashValue) \(e.rawValue)"
        case .windowEdge(let c, let e): return "window \(ObjectIdentifier(c).hashValue) \(e.rawValue)"
        case .tabs(let p, let g): return "tabs \(ObjectIdentifier(p).hashValue) \(g ?? -1)"
        case .sheet(let c): return "sheet \(ObjectIdentifier(c).hashValue)"
        }
    }

    private static func window(of t: DockTarget) -> NSWindow? {
        switch t {
        case .paneEdge(let c, _, _), .windowEdge(let c, _), .sheet(let c): return c.window
        case .tabs(let p, _): return p.window
        }
    }

    // MARK: Dropping

    static func drop(_ s: DockSource, on t: DockTarget, at m: NSPoint) {
        switch s {
        case .window(let src):
            dropWindow(src, on: t)
        case .pane(let p):
            dropPane(p, on: t)
        case .tab(let p, let i):
            dropTab(p, i, on: t)
        }
    }

    private static func dropWindow(_ src: BrowserWindowController, on t: DockTarget) {
        let moving = src.panes.filter { !$0.hasFTPTab }
        guard !moving.isEmpty else { NSSound.beep(); return }
        switch t {
        case .paneEdge(let dst, let q, let e):
            let (cargo, tree) = src.cargoTree(of: moving)
            guard dst.dropPanes(cargo, tree: tree, beside: q, edge: e) else { return }
        case .windowEdge(let dst, let e):
            let (cargo, tree) = src.cargoTree(of: moving)
            guard dst.dropPanes(cargo, tree: tree, beside: nil, edge: e) else { return }
        case .tabs(let q, let gap):
            q.acceptTabs(joined(moving.map { $0.cargo() }), at: gap)
        case .sheet(let dst):
            dst.pane.acceptTabs(joined(moving.map { $0.cargo() }), at: nil)
        }
        App.log.info("Window docked: \(moving.count) pane\(moving.count == 1 ? "" : "s")")
        if moving.count == src.panes.count { src.window?.close() } else { for p in moving { src.closePane(p) } }
    }

    private static func dropPane(_ p: BrowserPane, on t: DockTarget) {
        guard let src = p.host else { return }
        switch t {
        case .paneEdge(let dst, let q, let e):
            if dst === src { dst.movePaneInside(p, beside: q, edge: e); return }
            guard dst.dropPanes([p.cargo()], tree: .leaf(0), beside: q, edge: e) else { return }
        case .windowEdge(let dst, let e):
            if dst === src { dst.movePaneInside(p, beside: nil, edge: e); return }
            guard dst.dropPanes([p.cargo()], tree: .leaf(0), beside: nil, edge: e) else { return }
        case .tabs(let q, let gap):
            q.acceptTabs(p.cargo(), at: gap)
        case .sheet(let dst):
            dst.pane.acceptTabs(p.cargo(), at: nil)
        }
        App.log.info("Pane docked elsewhere")
        if src.panes.count > 1 { src.closePane(p) } else { src.window?.close() }
    }

    private static func dropTab(_ p: BrowserPane, _ i: Int, on t: DockTarget) {
        guard let c = p.cargo(tab: i) else { return }
        switch t {
        case .tabs(let q, let gap) where q === p:
            p.moveTab(i, toGap: gap ?? p.tabs.count)
            return
        case .paneEdge(let dst, let q, let e):
            guard dst.dropPanes([c], tree: .leaf(0), beside: q, edge: e) else { return }
        case .windowEdge(let dst, let e):
            guard dst.dropPanes([c], tree: .leaf(0), beside: nil, edge: e) else { return }
        case .tabs(let q, let gap):
            q.acceptTabs(c, at: gap)
        case .sheet(let dst):
            dst.pane.acceptTabs(c, at: nil)
        }
        App.log.info("Tab docked elsewhere")
        p.tabBarClose(i)                                   // its last tab: the pane (or window) closes
    }

    /// Several panes' tabs as one set (joining a bar): in order, the first pane's front tab shown.
    private static func joined(_ cs: [PaneCargo]) -> PaneCargo {
        var out = PaneCargo(tabs: [], recursive: [], active: 0, mode: cs.first?.mode ?? "list")
        if let f = cs.first { out.active = f.active }
        for c in cs { out.tabs += c.tabs; out.recursive += c.recursive }
        return out
    }

    /// Dropped outside every window: a pane or a tab on its own - a sheet as a floating sheet, anything else
    /// as a new window, there.
    static func undock(_ s: DockSource, at m: NSPoint) {
        guard let ad = NSApp.delegate as? AppDelegate else { return }
        let c: PaneCargo
        let done: () -> Void
        switch s {
        case .window:
            return
        case .pane(let p):
            guard let h = p.host, h.panes.count > 1 else { return }   // alone: it is its own window already
            c = p.cargo()
            done = { h.closePane(p) }
        case .tab(let p, let i):
            guard let h = p.host, h.panes.count > 1 || p.tabs.count > 1, let tc = p.cargo(tab: i) else { return }
            c = tc
            done = { p.tabBarClose(i) }
        }
        let made: BrowserWindowController?
        if c.mode == "photo" {          // alpha.106: a Contact Sheet comes out as a floating sheet
            made = ad.newFloatingSheet(tabs: c.tabs, recursive: c.recursive, active: c.active)
        } else {
            let w = ad.newWindow(path: c.tabs[max(0, min(c.active, c.tabs.count - 1))])
            w.pane.apply(c)
            made = w
        }
        if let win = made?.window {
            var f = win.frame
            f.origin = NSPoint(x: m.x - 80, y: m.y - f.height + 12)    // the title bar under the pointer
            if let vis = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame {
                f.origin.x = max(vis.minX, min(f.origin.x, vis.maxX - f.width))
                f.origin.y = max(vis.minY, min(f.origin.y, vis.maxY - f.height))
            }
            win.setFrame(f, display: true)
            win.makeKeyAndOrderFront(nil)
        }
        done()
        App.log.info("Undocked: " + (c.mode == "photo" ? "a floating Contact Sheet" : "a new window"))
    }

    // MARK: The highlight and the ghost

    private func showOverlay(_ r: NSRect, _ text: String, on t: DockTarget) {
        guard let w = WindowDocking.window(of: t) else { return }
        let p = overlay ?? {
            let np = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            np.isOpaque = false
            np.backgroundColor = .clear
            np.ignoresMouseEvents = true
            np.hasShadow = false
            // alpha.104 (user): a floating panel of its own, not a child of the window under it - attaching
            // it brought that window in front of the one being dragged, and it stayed there after passing
            np.level = .floating
            let v = NSView(frame: NSRect(origin: .zero, size: r.size))
            v.wantsLayer = true
            v.autoresizingMask = [.width, .height]
            let label = NSTextField(labelWithString: "")
            label.font = NSFont.boldSystemFont(ofSize: 12)
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: v.centerXAnchor),
                                         label.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                                         label.widthAnchor.constraint(lessThanOrEqualTo: v.widthAnchor, constant: -12)])
            np.contentView = v
            overlay = np
            return np
        }()
        let tm = ThemeManager.shared
        if let layer = p.contentView?.layer {
            layer.backgroundColor = tm.accent.withAlphaComponent(0.3).cgColor
            layer.borderColor = tm.accent.cgColor
            layer.borderWidth = 2
            layer.cornerRadius = 6
        }
        if let label = p.contentView?.subviews.first as? NSTextField {
            label.stringValue = text
            label.textColor = tm.text
        }
        _ = w
        p.setFrame(r, display: true)
        p.orderFront(nil)
        ghost?.orderFront(nil)
    }

    private func hideOverlay() {
        guard let p = overlay else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
    }

    private func showGhost(_ title: String, at m: NSPoint) {
        let g = ghost ?? {
            let np = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 180, height: 26), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
            np.isOpaque = false
            np.backgroundColor = .clear
            np.ignoresMouseEvents = true
            np.hasShadow = true
            np.level = .floating
            let v = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 26))
            v.wantsLayer = true
            v.autoresizingMask = [.width, .height]
            let label = NSTextField(labelWithString: "")
            label.font = NSFont.systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(label)
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 10),
                                         label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
                                         label.centerYAnchor.constraint(equalTo: v.centerYAnchor)])
            np.contentView = v
            ghost = np
            return np
        }()
        let tm = ThemeManager.shared
        g.contentView?.layer?.backgroundColor = tm.sidebar.withAlphaComponent(0.92).cgColor
        g.contentView?.layer?.borderColor = tm.accent.cgColor
        g.contentView?.layer?.borderWidth = 1
        g.contentView?.layer?.cornerRadius = 5
        if let label = g.contentView?.subviews.first as? NSTextField {
            label.stringValue = title
            label.textColor = tm.text
        }
        moveGhost(to: m)
        g.orderFront(nil)
    }

    private func moveGhost(to m: NSPoint) {
        ghost?.setFrameOrigin(NSPoint(x: m.x + 12, y: m.y - 34))
    }

    private func hideGhost() {
        ghost?.orderOut(nil)
    }
}
