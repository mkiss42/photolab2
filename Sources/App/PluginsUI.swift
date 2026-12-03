// PluginsUI.swift
// Plugins (P23, alpha.53; user's design): the Plugins icon at the bottom left of a PhotoLab window opens
// a grid of the added plugins in the style of the Dock's stacks; the menu bar has a Plugins menu with
// the same list. Both have Add Plugin and Remove Plugin. A plugin opens in its own window; PhotoLab's
// windows stay usable.

import AppKit

final class PluginGridController: NSViewController {
    private weak var popover: NSPopover?
    private let tileW: CGFloat = 96, tileH: CGFloat = 92

    init(popover: NSPopover) {
        self.popover = popover
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let plugins = PluginStore.shared.list()
        let cols = max(1, min(4, plugins.count))
        let rows = max(1, Int(ceil(Double(plugins.count) / Double(cols))))
        let gridW = CGFloat(cols) * tileW
        let width = max(300, gridW + 32)
        let gridH = plugins.isEmpty ? 64 : CGFloat(rows) * tileH
        let height = 16 + 22 + 8 + gridH + 12 + 28 + 14
        let v = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let title = NSTextField(labelWithString: plugins.count > 1 ? "Plugins   (drag to arrange)" : "Plugins")
        title.font = NSFont.boldSystemFont(ofSize: 13)
        title.frame = NSRect(x: 16, y: height - 16 - 20, width: width - 32, height: 20)
        v.addSubview(title)

        let gridTop = height - 16 - 22 - 8
        if plugins.isEmpty {
            let t = NSTextField(wrappingLabelWithString: "No plugins on this Mac yet. Add Plugin installs one from the Plugins folder of the PhotoLab disk image.")
            t.font = NSFont.systemFont(ofSize: 12)
            t.textColor = NSColor.secondaryLabelColor
            t.frame = NSRect(x: 16, y: gridTop - gridH, width: width - 32, height: gridH)
            v.addSubview(t)
        }
        let x0 = (width - gridW) / 2
        for (i, p) in plugins.enumerated() {
            let c = i % cols, r = i / cols
            let b = PluginTile(frame: NSRect(x: x0 + CGFloat(c) * tileW, y: gridTop - CGFloat(r + 1) * tileH, width: tileW, height: tileH))
            b.onMoved = { [weak self] from, point in self?.moveTile(from, to: point) }
            let icon = p.icon.copy() as? NSImage ?? p.icon
            icon.size = NSSize(width: 56, height: 56)
            b.image = icon
            b.imagePosition = .imageAbove
            b.isBordered = false
            b.title = p.manifest.name
            b.font = NSFont.systemFont(ofSize: 11)
            (b.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
            b.toolTip = p.manifest.name + " " + p.manifest.version + (p.manifest.summary.isEmpty ? "" : " \u{2014} " + p.manifest.summary)
            b.tag = i
            b.target = self
            b.action = #selector(openTile(_:))
            v.addSubview(b)
        }
        let add = NSButton(title: "Add Plugin", target: self, action: #selector(addPlugin(_:)))
        add.bezelStyle = .rounded
        add.sizeToFit()
        add.frame.origin = NSPoint(x: 14, y: 12)
        v.addSubview(add)
        let remove = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 150, height: 26), pullsDown: true)
        remove.addItem(withTitle: "Remove Plugin")
        for (i, p) in plugins.enumerated() {
            remove.addItem(withTitle: p.manifest.name)
            remove.lastItem?.tag = i
            remove.lastItem?.target = self
            remove.lastItem?.action = #selector(removePlugin(_:))
        }
        remove.isEnabled = !plugins.isEmpty
        remove.sizeToFit()
        remove.frame.origin = NSPoint(x: width - 14 - remove.frame.width, y: 12)
        v.addSubview(remove)
        view = v
        self.plugins = plugins
        self.gridOrigin = NSPoint(x: x0, y: gridTop)
        self.cols = cols
    }

    private var gridOrigin = NSPoint.zero
    private var cols = 1

    /// alpha.96 (user): a tile dragged to another place: the plugins take that order (grid and menu).
    private func moveTile(_ from: Int, to p: NSPoint) {
        guard from < plugins.count else { return }
        let c = max(0, min(cols - 1, Int((p.x - gridOrigin.x) / tileW)))
        let r = max(0, Int((gridOrigin.y - p.y) / tileH))
        let to = max(0, min(plugins.count - 1, r * cols + c))
        var ids = plugins.map { $0.manifest.id }
        if to != from {
            let id = ids.remove(at: from)
            ids.insert(id, at: to)
            PluginStore.shared.setOrder(ids)
        }
        if let pop = popover { pop.contentViewController = PluginGridController(popover: pop) }   // drawn again in the new order
    }

    private var plugins: [InstalledPlugin] = []

    @objc private func openTile(_ sender: NSButton) {
        guard sender.tag < plugins.count else { return }
        popover?.performClose(nil)
        PluginStore.shared.open(plugins[sender.tag])
    }

    @objc private func addPlugin(_ sender: Any?) {
        popover?.performClose(nil)
        PluginStore.shared.addPluginFromPanel(nil)
    }

    @objc private func removePlugin(_ sender: NSMenuItem) {
        guard sender.tag < plugins.count else { return }
        popover?.performClose(nil)
        PluginStore.shared.remove(plugins[sender.tag])
    }
}

enum PluginsUI {
    private static var current: NSPopover?

    /// The grid, from the Plugins icon.
    static func showGrid(from button: NSView) {
        if let c = current, c.isShown { c.performClose(nil); return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.appearance = NSAppearance(named: .vibrantDark)     // as the Dock's stacks
        pop.contentViewController = PluginGridController(popover: pop)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        current = pop
    }

    /// The Plugins menu (menu bar): rebuilt each time it opens.
    final class MenuDelegate: NSObject, NSMenuDelegate {
        private var plugins: [InstalledPlugin] = []

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            plugins = PluginStore.shared.list()
            if plugins.isEmpty {
                let none = NSMenuItem(title: "No Plugins Added", action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
            for (i, p) in plugins.enumerated() {
                let it = NSMenuItem(title: p.manifest.name, action: #selector(open(_:)), keyEquivalent: "")
                it.target = self
                it.tag = i
                let img = p.icon.copy() as? NSImage ?? p.icon
                img.size = NSSize(width: 16, height: 16)
                it.image = img
                if p.manifest.incompatibility != nil { it.isEnabled = false; it.toolTip = p.manifest.incompatibility }
                menu.addItem(it)
            }
            menu.addItem(NSMenuItem.separator())
            let add = NSMenuItem(title: "Add Plugin", action: #selector(PluginStore.addPluginFromPanel(_:)), keyEquivalent: "")
            add.target = PluginStore.shared
            menu.addItem(add)
            let rem = NSMenuItem(title: "Remove Plugin", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (i, p) in plugins.enumerated() {
                let it = NSMenuItem(title: p.manifest.name, action: #selector(remove(_:)), keyEquivalent: "")
                it.target = self
                it.tag = i
                sub.addItem(it)
            }
            rem.submenu = sub
            rem.isEnabled = !plugins.isEmpty
            menu.addItem(rem)
        }

        @objc func open(_ sender: NSMenuItem) { if sender.tag < plugins.count { PluginStore.shared.open(plugins[sender.tag]) } }
        @objc func remove(_ sender: NSMenuItem) { if sender.tag < plugins.count { PluginStore.shared.remove(plugins[sender.tag]) } }
    }
    static let menuDelegate = MenuDelegate()

    static func makeMenuItem() -> NSMenuItem {
        let m = NSMenu(title: "Plugins")
        m.delegate = menuDelegate
        m.autoenablesItems = false
        let it = NSMenuItem(title: "Plugins", action: nil, keyEquivalent: "")
        it.submenu = m
        return it
    }
}

/// alpha.96: a plugin tile that opens on a click and can be dragged to another place in the grid.
final class PluginTile: NSButton {
    var onMoved: ((Int, NSPoint) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard let win = window, let sup = superview else { super.mouseDown(with: event); return }
        let start = sup.convert(event.locationInWindow, from: nil)
        let origin = frame.origin
        var dragging = false
        while let e = win.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = sup.convert(e.locationInWindow, from: nil)
            if e.type == .leftMouseUp {
                if dragging {
                    onMoved?(tag, NSPoint(x: frame.midX, y: frame.midY))
                } else {
                    frame.origin = origin
                    _ = sendAction(action, to: target)
                }
                return
            }
            if !dragging && hypot(p.x - start.x, p.y - start.y) > 4 {
                dragging = true
                sup.addSubview(self, positioned: .above, relativeTo: nil)     // on top of the others
                alphaValue = 0.75
            }
            if dragging { frame.origin = NSPoint(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y) }
        }
    }
}

/// The Plugins icon at the bottom of the sidebar.
final class PluginsButton: NSButton {
    convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        image = PluginIcons.grid(size: 16)
        imagePosition = .imageOnly
        isBordered = false
        toolTip = "Plugins"
        target = self
        action = #selector(clicked(_:))
    }
    @objc private func clicked(_ sender: Any?) { PluginsUI.showGrid(from: self) }
}
