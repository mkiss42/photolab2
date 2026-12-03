// WindowDocking.swift
// 1.0.0-alpha.24 (user): dock a window into another as panes - drag a window by its title bar and hold
// the pointer over another PhotoLab window's top bar (title bar + the pane's top bar): the bar lights
// up after a moment; let go and the dragged window's panes (with their tabs, history and view mode)
// become panes of that window, and the dragged window closes. Windows passing over each other quickly
// do nothing (the bar must be held for a moment). FTP panes and contact sheet windows are not docked.
//
// How: AppKit tells the window when a drag starts (windowWillMove); while the mouse button is down a
// timer follows the pointer (works with the system's own window dragging, which keeps the app free).

import AppKit

final class WindowDocking {
    static let shared = WindowDocking()

    private var timer: Timer?
    private weak var source: BrowserWindowController?
    private weak var target: BrowserWindowController?
    private var hoverSince: Date?
    private var overlay: NSPanel?
    private var armed = false
    /// How long the pointer must stay on the top bar before letting go docks.
    private let hold: TimeInterval = 0.35

    /// The band of a window that takes a docking window: its title bar and the pane's top bar.
    static func dockRect(_ w: NSWindow) -> NSRect {
        let titleBar = max(0, w.frame.height - w.contentLayoutRect.height)
        let band = titleBar + 40
        return NSRect(x: w.frame.minX, y: w.frame.maxY - band, width: w.frame.width, height: band)
    }

    func dragBegan(_ c: BrowserWindowController) {
        guard !c.isContactSheet, c.panes.contains(where: { !$0.isFTP }) else { return }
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
        target = nil
        hoverSince = nil
        armed = false
    }

    private func tick() {
        guard let src = source, let sw = src.window, sw.isVisible else { stop(); return }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            finish()
            return
        }
        let m = NSEvent.mouseLocation
        var found: BrowserWindowController?
        // The frontmost PhotoLab window under the pointer (other than the one being dragged) decides.
        for w in NSApp.orderedWindows where w !== sw && w !== overlay && w.isVisible && !w.isMiniaturized {
            guard let c = w.windowController as? BrowserWindowController else { continue }
            guard w.frame.contains(m) else { continue }
            if !c.isContactSheet && WindowDocking.dockRect(w).contains(m) { found = c }
            break
        }
        if found !== target {
            target = found
            hoverSince = found == nil ? nil : Date()
            armed = false
            hideOverlay()
            return
        }
        if let t = target, !armed, let since = hoverSince, Date().timeIntervalSince(since) >= hold {
            armed = true
            showOverlay(on: t)
        }
    }

    private func finish() {
        let src = source, dst = target, go = armed
        stop()
        source = nil
        guard go, let s = src, let d = dst, s !== d else { return }
        WindowDocking.dock(s, into: d)
    }

    // MARK: The highlight

    private func showOverlay(on c: BrowserWindowController) {
        guard let w = c.window else { return }
        let r = WindowDocking.dockRect(w)
        let p = overlay ?? {
            let np = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            np.isOpaque = false
            np.backgroundColor = .clear
            np.ignoresMouseEvents = true
            np.hasShadow = false
            let v = NSView(frame: NSRect(origin: .zero, size: r.size))
            v.wantsLayer = true
            v.autoresizingMask = [.width, .height]
            let label = NSTextField(labelWithString: "Let go to add as a pane")
            label.font = NSFont.boldSystemFont(ofSize: 12)
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: v.centerXAnchor),
                                         label.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -10)])
            np.contentView = v
            overlay = np
            return np
        }()
        let tm = ThemeManager.shared
        if let layer = p.contentView?.layer {
            layer.backgroundColor = tm.accent.withAlphaComponent(0.35).cgColor
            layer.borderColor = tm.accent.cgColor
            layer.borderWidth = 2
            layer.cornerRadius = 6
        }
        (p.contentView?.subviews.first as? NSTextField)?.textColor = tm.text
        p.setFrame(r, display: true)
        if p.parent !== w {
            p.parent?.removeChildWindow(p)
            w.addChildWindow(p, ordered: .above)
        }
        p.orderFront(nil)
    }

    private func hideOverlay() {
        guard let p = overlay else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
    }

    // MARK: Docking

    /// Moves the source window's panes (all but FTP panes) into the target window, as panes, with their
    /// tabs, history and view mode; closes the source window when nothing is left in it.
    static func dock(_ src: BrowserWindowController, into dst: BrowserWindowController) {
        var moved: [BrowserPane] = []
        var full = false
        for p in src.panes where !p.isFTP {
            if dst.panes.count >= BrowserWindowController.maxPanes { full = true; break }
            p.saveTabState()
            let st = p.savedState(size: 0)
            guard !st.tabs.isEmpty else { continue }
            let a = min(max(0, st.active), st.tabs.count - 1)
            guard let np = dst.addPane(path: st.tabs[a].path, after: dst.panes.last) else { full = true; break }
            np.restoreTabs(st.tabs.map { $0.path }, active: a)
            np.restoreViewMode(st.viewMode)
            if st.viewMode == "sheet" { np.restoreRecursive(st.tabs.map { $0.recursive == true }) }   // alpha.100
            moved.append(p)
        }
        App.log.info("Window docked: \(moved.count) pane\(moved.count == 1 ? "" : "s") added (\(dst.panes.count) now)" + (full ? ", window full" : ""))
        if moved.isEmpty {
            NSSound.beep()
            return
        }
        if moved.count == src.panes.count {
            src.window?.close()
        } else {
            for p in moved { src.closePane(p) }
        }
        dst.window?.makeKeyAndOrderFront(nil)
        if full {
            dst.panes.last?.showMessage("Up to \(BrowserWindowController.maxPanes) panes",
                                        "The rest stayed in their window. Close a pane here to dock more.", style: .informational)
        }
    }
}
