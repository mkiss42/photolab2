// GlobalMode.swift - alpha.78 (user): "Global PhotoLab Mode" (Settings > General).
//
// PhotoLab draws the Desktop and adds a dock of its own:
// - Finder's Desktop icons are hidden (Finder's CreateDesktop setting, Finder restarted once) and a
//   transparent PhotoLab window at the Desktop-icon level on EVERY display, on every desktop (Space),
//   shows the Desktop folder (and drives): PhotoLab thumbnails for pictures, select, drag to arrange (also
//   from one display to another) or to any app, drop to copy or move in, double-click to open (folders in
//   PhotoLab), right-click menus, rename in place, Trash, Undo. An item keeps its display and place; new
//   items go to the main display; items of a display that is unplugged show on the main one meanwhile and
//   go back when it returns. Displays added, removed or rearranged rebuild the windows.
// - The PhotoLab dock: a strip at the left, bottom or right edge with Home, the Desktop, the sidebar's
//   favourites, the mounted drives and shares, recent folders and the Trash. Click to open in PhotoLab,
//   drop items onto one to copy or move them there (onto the Trash: to the Trash). It can hide until the
//   pointer reaches that edge.
// Finder keeps running for everything else. When PhotoLab quits, Finder's Desktop comes back (Finder
// restarted once); it is hidden again when PhotoLab starts with the mode on.
// Files change only through FileOperations (App.ops); a name clash keeps both items.

import AppKit

final class GlobalMode: NSObject {
    static let shared = GlobalMode()

    // MARK: Settings

    private static let d = UserDefaults.standard
    static var enabled: Bool {
        get { return d.bool(forKey: "globalMode") }
        set { d.set(newValue, forKey: "globalMode") }
    }
    /// "left", "bottom" or "right"
    static var dockEdge: String {
        get { return d.string(forKey: "globalDockEdge") ?? "left" }
        set { d.set(newValue, forKey: "globalDockEdge"); shared.rebuildDock() }
    }
    static var dockAutoHide: Bool {
        get { return d.object(forKey: "globalDockAutoHide") == nil ? true : d.bool(forKey: "globalDockAutoHide") }
        set { d.set(newValue, forKey: "globalDockAutoHide"); shared.rebuildDock() }
    }
    static var showDrives: Bool {
        get { return d.object(forKey: "globalShowDrives") == nil ? true : d.bool(forKey: "globalShowDrives") }
        set { d.set(newValue, forKey: "globalShowDrives"); shared.reloadDesktop() }
    }
    static var iconSize: Int {
        get { let v = d.integer(forKey: "globalIconSize"); return v >= 32 && v <= 128 ? v : 64 }
        set { d.set(newValue, forKey: "globalIconSize"); shared.reloadDesktop() }
    }
    /// Desktop item -> "display|column,row" (DesktopLayout; "column,row" alone = the main display); volumes
    /// as "vol:" + name.
    static var slots: [String: String] {
        get { return d.dictionary(forKey: "globalDesktopSlots") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "globalDesktopSlots") }
    }

    static var desktopFolder: String { return Paths.join(NSHomeDirectory(), "Desktop") }

    // MARK: Running

    private(set) var running = false
    fileprivate var desktops: [GlobalDesktopWindow] = []
    fileprivate var allItems: [DeskItem] = []
    /// Items arriving by a drop, paste or New Folder: the display and slot they should take (by name).
    fileprivate var wantSlot: [String: (screen: String, slot: DesktopSlot)] = [:]
    fileprivate var renameAfterLoad: String?
    private var reloadPending = false
    private var watchSource: DispatchSourceFileSystemObject?
    private var dock: GlobalDockPanel?
    private var observers: [NSObjectProtocol] = []
    let undo = UndoManager()

    /// At launch: with the mode on, Finder's Desktop is hidden and PhotoLab's shown.
    func startAtLaunch() {
        if GlobalMode.enabled { start(restartFinder: true) }
    }

    func start(restartFinder: Bool) {
        if running { return }
        running = true
        App.log.info("Global PhotoLab Mode: on")
        if restartFinder { GlobalMode.setFinderDesktop(false) }
        build()
        let nc = NotificationCenter.default, wc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.build()
        })
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(wc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                self?.reloadDesktop()
                self?.dock?.view.reload()
            })
        }
        observers.append(nc.addObserver(forName: .findVolumesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.dock?.view.reload()
        })
        observers.append(nc.addObserver(forName: .findThemeChanged, object: nil, queue: .main) { [weak self] _ in
            for d in self?.desktops ?? [] { d.view.needsDisplay = true }
            self?.dock?.view.needsDisplay = true
        })
    }

    func stop(restartFinder: Bool) {
        if !running { return }
        running = false
        App.log.info("Global PhotoLab Mode: off")
        for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
        stopWatching()
        for d in desktops { d.orderOut(nil) }
        desktops = []
        dock?.view.stopTimer()
        dock?.orderOut(nil)
        dock = nil
        if restartFinder { GlobalMode.setFinderDesktop(true) }
    }

    /// PhotoLab quits: Finder's Desktop comes back.
    func appWillQuit() {
        if running { GlobalMode.setFinderDesktop(true) }
    }

    /// One Desktop window per display (the main display first); kept for displays still there.
    private func build() {
        guard running else { return }
        var keep: [GlobalDesktopWindow] = []
        for sc in NSScreen.screens {
            let k = GlobalMode.screenKey(sc)
            let w = desktops.first(where: { $0.view.screenKey == k }) ?? GlobalDesktopWindow(screen: sc)
            w.fit(sc)
            w.orderFront(nil)
            keep.append(w)
        }
        for d in desktops where !keep.contains(where: { $0 === d }) { d.orderOut(nil) }
        desktops = keep
        if watchSource == nil { startWatching() }
        reloadDesktop()
        rebuildDock()
    }

    // MARK: Desktop items (shared by the displays)

    /// A display's lasting name (its UUID; the same after a restart or replugging).
    static func screenKey(_ sc: NSScreen) -> String {
        guard let n = sc.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return "main" }
        if let u = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue(), let str = CFUUIDCreateString(nil, u) {
            return str as String
        }
        return "d\(n.uint32Value)"
    }

    var mainScreenKey: String { return desktops.first?.view.screenKey ?? "main" }

    /// "display|c,r" (or the older "c,r" = main display).
    func parseSlot(_ v: String) -> (screen: String, slot: DesktopSlot)? {
        if let bar = v.range(of: "|") {
            guard let sl = DesktopSlot(key: String(v[bar.upperBound...])) else { return nil }
            return (String(v[..<bar.lowerBound]), sl)
        }
        guard let sl = DesktopSlot(key: v) else { return nil }
        return (mainScreenKey, sl)
    }

    func reloadDesktop() {
        if reloadPending || !running { return }
        reloadPending = true
        let showDrives = GlobalMode.showDrives
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let desk = GlobalMode.desktopFolder
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: desk)) ?? [])
                .filter { !$0.hasPrefix(".") && $0 != "Icon\r" }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            var list: [DeskItem] = []
            if showDrives {
                for v in GlobalMode.volumes() { list.append(DeskItem(path: v, name: Paths.lastComponent(v), isVolume: true, isFolder: true)) }
            }
            for n in names {
                let p = Paths.join(desk, n)
                var isDir: ObjCBool = false
                _ = FileManager.default.fileExists(atPath: p, isDirectory: &isDir)
                let folder = isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: p)
                list.append(DeskItem(path: p, name: n, isVolume: false, isFolder: folder))
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.reloadPending = false
                s.allItems = list
                s.arrange()
                if let r = s.renameAfterLoad, let v = s.desktops.first(where: { $0.view.has(r) }) {
                    s.renameAfterLoad = nil
                    v.view.renameNow(r)
                }
            }
        }
    }

    /// Every item to a display and slot: a saved display that is there keeps the item; items without a
    /// place, or whose display is unplugged, go to the main display (the unplugged display's place is kept
    /// for when it returns).
    func arrange() {
        guard !desktops.isEmpty else { return }
        var saved = GlobalMode.slots
        let present = Set(desktops.map { $0.view.screenKey })
        let main = mainScreenKey
        func view(_ k: String) -> GlobalDesktopView? { return desktops.first(where: { $0.view.screenKey == k })?.view }
        // Wanted places (drop, paste, New Folder): the nearest free slot there.
        if !wantSlot.isEmpty {
            var taken: [String: Set<DesktopSlot>] = [:]
            for it in allItems where wantSlot[it.name] == nil {
                if let v = saved[it.key], let p = parseSlot(v) { taken[p.screen, default: []].insert(p.slot) }
            }
            for it in allItems {
                guard let w = wantSlot[it.name], let v = view(w.screen),
                    let sl = v.layout.nearestFree(to: w.slot, taken: taken[w.screen] ?? []) else { continue }
                saved[it.key] = w.screen + "|" + sl.key
                taken[w.screen, default: []].insert(sl)
            }
            wantSlot.removeAll()
        }
        var groups: [String: [DeskItem]] = [:]
        for it in allItems {
            if let v = saved[it.key], let p = parseSlot(v), present.contains(p.screen) {
                groups[p.screen, default: []].append(it)
            } else {
                groups[main, default: []].append(it)
            }
        }
        var keep: [String: String] = [:]
        // places on unplugged displays are kept
        for it in allItems { if let v = saved[it.key], let p = parseSlot(v), !present.contains(p.screen) { keep[it.key] = v } }
        for d in desktops {
            let k = d.view.screenKey
            let its = groups[k] ?? []
            var own: [String: String] = [:]
            for it in its { if let v = saved[it.key], let p = parseSlot(v), p.screen == k { own[it.key] = p.slot.key } }
            let placed = d.view.layout.place(its.map { $0.key }, saved: own)
            for (n, sl) in placed where keep[n] == nil { keep[n] = k + "|" + sl.key }
            d.view.show(its, placed)
        }
        GlobalMode.slots = keep
    }

    private func startWatching() {
        let fd = Darwin.open(GlobalMode.desktopFolder, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link], queue: .main)
        src.setEventHandler { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.reloadDesktop() }
        }
        src.setCancelHandler { _ = Darwin.close(fd) }
        src.resume()
        watchSource = src
    }

    private func stopWatching() {
        watchSource?.cancel()
        watchSource = nil
    }

    func rebuildDock() {
        guard running else { return }
        if dock == nil { dock = GlobalDockPanel() }
        dock?.view.reload()
    }

    // MARK: Finder's Desktop

    /// Finder's own Desktop icons on or off (its CreateDesktop setting), then Finder restarted so it takes it.
    static func setFinderDesktop(_ show: Bool) {
        let finder = "com.apple.finder" as CFString
        let value: CFPropertyList? = show ? nil : kCFBooleanFalse
        CFPreferencesSetAppValue("CreateDesktop" as CFString, value, finder)
        _ = CFPreferencesAppSynchronize(finder)
        App.log.info("Finder's Desktop icons: \(show ? "shown" : "hidden"); Finder restarted")
        let p = Process()
        p.launchPath = "/usr/bin/killall"
        p.arguments = ["Finder"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { App.log.warn("W-GLOBAL-1 Finder could not be restarted") }
        // Finder normally comes back by itself; make sure it does.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty {
                _ = NSWorkspace.shared.launchApplication(withBundleIdentifier: "com.apple.finder", options: [.withoutActivation],
                                                     additionalEventParamDescriptor: nil, launchIdentifier: nil)
            }
        }
    }

    // MARK: Shared actions (Desktop and dock)

    /// Open in PhotoLab (folders, drives) or with its app (files, apps).
    static func open(_ path: String) {
        var isDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path) {
            NSApp.activate(ignoringOtherApps: true)
            _ = (NSApp.delegate as? AppDelegate)?.newWindow(path: path)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
    }

    /// A PhotoLab window on the item's folder with the item selected.
    static func showInPhotoLab(_ path: String) {
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.openPaths([path])
    }

    static func getInfo(_ paths: [String]) {
        NSApp.activate(ignoringOtherApps: true)
        for p in paths.prefix(10) {
            var e: Int32 = 0
            if let f = FileEntry.make(path: p, err: &e) { InfoWindowController.show(f) }
        }
    }

    /// Copy or move items into a folder (off the main thread; a name clash keeps both). `done` gets the
    /// new paths, on the main thread.
    func transfer(_ sources: [String], into dest: String, move: Bool, done: (([String]) -> Void)? = nil) {
        App.log.info("GLOBAL \(move ? "move" : "copy") \(sources.count) item(s) into a folder")
        DispatchQueue.global(qos: .userInitiated).async {
            let r = move ? App.ops.move(sources, into: dest, choose: { _ in .keepBoth })
                         : App.ops.copy(sources, into: dest, choose: { _ in .keepBoth })
            DispatchQueue.main.async {
                if let u = r.undo { self.registerUndo(u) }
                if !r.failed.isEmpty { GlobalMode.report(move ? "Some items could not be moved" : "Some items could not be copied", r) }
                NotificationCenter.default.post(name: .findFoldersChanged, object: nil,
                                                userInfo: ["folders": Array(Set(sources.map { Paths.parent($0) } + [dest])), "into": dest])
                done?(r.done.map { $0.to })
            }
        }
    }

    func trash(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        App.log.info("GLOBAL trash \(paths.count) item(s)")
        DispatchQueue.global(qos: .userInitiated).async {
            let r = App.ops.trash(paths)
            DispatchQueue.main.async {
                if let u = r.undo { self.registerUndo(u) }
                if !r.failed.isEmpty { GlobalMode.report("Some items could not be moved to the Trash", r) }
                NotificationCenter.default.post(name: .findFoldersChanged, object: nil, userInfo: ["folders": Array(Set(paths.map { Paths.parent($0) }))])
            }
        }
    }

    func registerUndo(_ record: UndoRecord) {
        let name = record.actionName
        undo.registerUndo(withTarget: self) { t in t.performUndo(record, name: name) }
        undo.setActionName(name)
    }

    private func performUndo(_ record: UndoRecord, name: String) {
        do {
            if let redo = try App.ops.undo(record) {
                undo.registerUndo(withTarget: self) { t in t.performUndo(redo, name: name) }
                undo.setActionName(name)
            }
        } catch {
            App.log.warn("Undo \(name) failed on the Desktop: \(error)")
            GlobalMode.message("\(name) could not be undone", "\(error)")
        }
        reloadDesktop()
    }

    static func report(_ title: String, _ r: BatchReport) {
        message(title, r.dialogSummary + (r.done.isEmpty ? "" : "\nThe others were done; nothing was lost."))
    }

    static func message(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = ThemedAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    /// Mounted drives and shares, as Finder would put them on the Desktop (not the startup disk).
    static func volumes() -> [String] {
        let keys: [URLResourceKey] = [.volumeIsRootFileSystemKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [String] = []
        for u in urls {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.volumeIsRootFileSystem == true || v?.volumeIsBrowsable == false { continue }
            if u.path == "/" || !u.path.hasPrefix("/Volumes/") { continue }
            out.append(u.path)
        }
        return out.sorted { $0.lowercased() < $1.lowercased() }
    }

    static func isVolume(_ path: String) -> Bool {
        return path.hasPrefix("/Volumes/") && Paths.parent(path) == "/Volumes"
    }
}

// MARK: - The Desktop

struct DeskItem {
    let path: String
    let name: String
    let isVolume: Bool
    let isFolder: Bool       // folders and drives (drop targets), not packages
    var key: String { return isVolume ? "vol:" + name : name }
}

final class GlobalDesktopWindow: NSWindow, NSWindowDelegate {
    let view: GlobalDesktopView

    init(screen: NSScreen) {
        view = GlobalDesktopView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.screenKey = GlobalMode.screenKey(screen)
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)))
        // every desktop (Space), stays put in Mission Control, not in Cmd-` cycling
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        delegate = self
        contentView = view
        fit(screen)
    }

    func fit(_ screen: NSScreen) {
        setFrame(screen.frame, display: false)
        view.screenFrame = screen.frame
        view.visibleFrame = screen.visibleFrame
        view.needsDisplay = true
    }

    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return false }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { return GlobalMode.shared.undo }
}

final class GlobalDesktopView: NSView, NSDraggingSource, NSTextFieldDelegate {
    typealias Item = DeskItem

    var screenKey = "main"
    var screenFrame = NSRect.zero
    var visibleFrame = NSRect.zero
    private var items: [Item] = []
    private var slotOf: [String: DesktopSlot] = [:]      // item key -> slot
    private var selected = Set<String>()                 // paths
    private var icons: [String: NSImage] = [:]
    private var thumbsAsked = Set<String>()
    private var editor: NSTextField?
    private var editing: Item?
    private var band: NSRect?
    private var bandStart = NSPoint.zero
    private var bandBase = Set<String>()
    private var downItem: Item?
    private var downPoint = NSPoint.zero
    fileprivate var dragGrab: DesktopSlot?
    private var dropHighlight: String?

    override var isFlipped: Bool { return true }
    override var acceptsFirstResponder: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Geometry

    private var iconSize: CGFloat { return CGFloat(GlobalMode.iconSize) }
    private var cell: NSSize { return NSSize(width: iconSize + 44, height: iconSize + 46) }
    /// The usable area (below the menu bar, clear of the system Dock), in this view's coordinates.
    private var area: NSRect {
        let x = visibleFrame.minX - screenFrame.minX
        let y = screenFrame.maxY - visibleFrame.maxY
        return NSRect(x: x, y: y, width: visibleFrame.width, height: visibleFrame.height)
    }
    var layout: DesktopLayout {
        return DesktopLayout(width: Double(max(area.width, 100)), height: Double(max(area.height, 100)),
                             cellWidth: Double(cell.width), cellHeight: Double(cell.height), margin: 12)
    }
    private func cellRect(_ s: DesktopSlot) -> NSRect {
        let o = layout.origin(s)
        return NSRect(x: area.minX + CGFloat(o.x), y: area.minY + CGFloat(o.y), width: cell.width, height: cell.height)
    }
    private func iconRect(_ c: NSRect) -> NSRect {
        return NSRect(x: c.midX - iconSize / 2, y: c.minY + 4, width: iconSize, height: iconSize)
    }
    private func labelRect(_ c: NSRect) -> NSRect {
        return NSRect(x: c.minX + 2, y: c.minY + iconSize + 7, width: c.width - 4, height: 34)
    }
    private func item(at p: NSPoint) -> Item? {
        for it in items {
            guard let s = slotOf[it.key] else { continue }
            let c = cellRect(s)
            if iconRect(c).insetBy(dx: -4, dy: -4).contains(p) || labelRect(c).contains(p) { return it }
        }
        return nil
    }
    private func slot(at p: NSPoint) -> DesktopSlot {
        return layout.slot(atX: Double(p.x - area.minX), y: Double(p.y - area.minY))
    }

    // MARK: Contents (GlobalMode.arrange)

    func show(_ its: [Item], _ slots: [String: DesktopSlot]) {
        items = its
        slotOf = slots
        let paths = Set(its.map { $0.path })
        selected = selected.filter { paths.contains($0) }
        needsDisplay = true
    }

    func has(_ path: String) -> Bool { return items.contains { $0.path == path } }

    func renameNow(_ path: String) {
        guard let it = items.first(where: { $0.path == path }) else { return }
        selected = [path]
        beginRename(it)
    }

    fileprivate func selectedItems() -> [Item] { return items.filter { selected.contains($0.path) } }
    fileprivate func slotOfItem(_ key: String) -> DesktopSlot? { return slotOf[key] }
    fileprivate func select(_ paths: Set<String>) { selected = paths; needsDisplay = true }

    // MARK: Drawing

    private func icon(_ it: Item) -> NSImage {
        if let i = icons[it.path] { return i }
        let i = NSWorkspace.shared.icon(forFile: it.path)
        icons[it.path] = i
        if !it.isFolder && PhotoFormats.isImage(it.name) && !thumbsAsked.contains(it.path) {
            thumbsAsked.insert(it.path)
            let p = it.path, px = Int(iconSize * 2)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let cg = ImageMeta.thumbnail(path: p, maxPixels: px, way: .own) else { return }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                DispatchQueue.main.async { self?.icons[p] = img; self?.needsDisplay = true }
            }
        }
        return i
    }

    func forgetIcons() { icons.removeAll(); thumbsAsked.removeAll() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        dirtyRect.fill(using: .copy)
        let tm = ThemeManager.shared
        let font = NSFont.systemFont(ofSize: iconSize >= 64 ? 12 : 11, weight: .medium)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.85)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2.5
        for it in items {
            guard let s = slotOf[it.key] else { continue }
            let c = cellRect(s)
            if !c.intersects(dirtyRect) { continue }
            let sel = selected.contains(it.path), hot = dropHighlight == it.path
            let ir = iconRect(c)
            if sel || hot {
                (hot ? tm.accent.withAlphaComponent(0.35) : NSColor(white: 0, alpha: 0.32)).setFill()
                NSBezierPath(roundedRect: ir.insetBy(dx: -4, dy: -4), xRadius: 6, yRadius: 6).fill()
            }
            // the picture, keeping its proportions inside the icon square
            let img = icon(it)
            var r = ir
            let sz = img.size
            if sz.width > 0 && sz.height > 0 {
                let k = min(ir.width / sz.width, ir.height / sz.height)
                r = NSRect(x: ir.midX - sz.width * k / 2, y: ir.midY - sz.height * k / 2, width: sz.width * k, height: sz.height * k)
            }
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
            if editing?.path == it.path { continue }
            // the name: two lines, centred, white with a shadow (or on the selection colour)
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.lineBreakMode = .byTruncatingMiddle
            let lr = labelRect(c)
            let name = it.name as NSString
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para, .foregroundColor: NSColor.white]
            let fit = name.boundingRect(with: NSSize(width: lr.width, height: 40), options: [.usesLineFragmentOrigin], attributes: attrs)
            let h = min(lr.height, ceil(fit.height))
            let w = min(lr.width, ceil(fit.width) + 8)
            let tr = NSRect(x: lr.midX - w / 2, y: lr.minY, width: w, height: h + 2)
            if sel {
                NSColor.selectedContentBackgroundColorCompat.setFill()
                NSBezierPath(roundedRect: tr, xRadius: 4, yRadius: 4).fill()
            } else {
                attrs[.shadow] = shadow
            }
            name.draw(with: tr.insetBy(dx: 2, dy: 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
        if let b = band {
            NSColor(white: 1, alpha: 0.12).setFill()
            b.fill()
            NSColor(white: 1, alpha: 0.55).setStroke()
            NSBezierPath(rect: b.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        endRename(commit: true)
        let p = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags
        downPoint = p
        dragGrab = nil
        if !flags.contains(.command) && !flags.contains(.shift) {
            for d in GlobalMode.shared.desktops where d.view !== self { d.view.select([]) }   // one selection across displays
        }
        if let it = item(at: p) {
            downItem = it
            if flags.contains(.command) {
                if selected.contains(it.path) { selected.remove(it.path) } else { selected.insert(it.path) }
            } else if flags.contains(.shift) {
                selected.insert(it.path)
            } else if !selected.contains(it.path) {
                selected = [it.path]
            }
            if event.clickCount == 2 && !flags.contains(.command) {
                for q in selected { GlobalMode.open(q) }
                downItem = nil
            }
        } else {
            downItem = nil
            bandStart = p
            bandBase = flags.contains(.command) || flags.contains(.shift) ? selected : []
            selected = bandBase
            band = NSRect(origin: p, size: .zero)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let it = downItem {
            guard hypot(p.x - downPoint.x, p.y - downPoint.y) > 4 else { return }
            downItem = nil
            if !selected.contains(it.path) { selected = [it.path] }
            dragGrab = slotOf[it.key]
            startDrag(event)
            return
        }
        if band != nil {
            let r = NSRect(x: min(p.x, bandStart.x), y: min(p.y, bandStart.y), width: abs(p.x - bandStart.x), height: abs(p.y - bandStart.y))
            band = r
            var s = bandBase
            for it in items {
                guard let sl = slotOf[it.key] else { continue }
                let c = cellRect(sl)
                if r.intersects(iconRect(c)) || r.intersects(labelRect(c)) { s.insert(it.path) }
            }
            selected = s
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if band != nil { band = nil; needsDisplay = true }
        downItem = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        endRename(commit: true)
        if let it = item(at: p) {
            if !selected.contains(it.path) { selected = [it.path]; needsDisplay = true }
            return itemMenu()
        }
        selected = []
        needsDisplay = true
        return desktopMenu(at: p)
    }

    private func mi(_ t: String, _ a: Selector, _ rep: Any? = nil) -> NSMenuItem {
        let m = NSMenuItem(title: t, action: a, keyEquivalent: "")
        m.target = self
        m.representedObject = rep
        return m
    }

    private func itemMenu() -> NSMenu {
        let m = NSMenu()
        let sel = selectedItems()
        m.addItem(mi("Open", #selector(openSel(_:))))
        if sel.count == 1 { m.addItem(mi(sel[0].isFolder ? "Open in PhotoLab" : "Show in PhotoLab", #selector(showSel(_:)))) }
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Get Info", #selector(infoSel(_:))))
        if sel.count == 1 && !sel[0].isVolume { m.addItem(mi("Rename", #selector(renameSel(_:)))) }
        m.addItem(mi(sel.count == 1 ? "Copy \u{201C}\(sel[0].name)\u{201D}" : "Copy \(sel.count) Items", #selector(copy(_:))))
        m.addItem(NSMenuItem.separator())
        if sel.allSatisfyCompat({ $0.isVolume }) {
            m.addItem(mi(sel.count == 1 ? "Eject \u{201C}\(sel[0].name)\u{201D}" : "Eject", #selector(ejectSel(_:))))
        } else if !sel.contains(where: { $0.isVolume }) {
            m.addItem(mi("Move to Trash", #selector(trashSel(_:))))
        }
        return m
    }

    private var menuPoint = NSPoint.zero
    private func desktopMenu(at p: NSPoint) -> NSMenu {
        menuPoint = p
        let m = NSMenu()
        m.addItem(mi("New Folder", #selector(newFolder(_:))))
        if NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            m.addItem(mi("Paste Items", #selector(paste(_:))))
        }
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Open the Desktop in PhotoLab", #selector(openDesktop(_:))))
        m.addItem(mi("Clean Up", #selector(cleanUp(_:))))
        let sort = NSMenuItem(title: "Clean Up By", action: nil, keyEquivalent: "")
        let sm = NSMenu()
        for (t, k) in [("Name", "name"), ("Kind", "kind"), ("Date Modified", "modified"), ("Size", "size")] { sm.addItem(mi(t, #selector(cleanUpBy(_:)), k)) }
        sort.submenu = sm
        m.addItem(sort)
        let size = NSMenuItem(title: "Icon Size", action: nil, keyEquivalent: "")
        let zm = NSMenu()
        for s in [48, 64, 80, 96, 128] {
            let x = mi("\(s) points", #selector(iconSizeChosen(_:)), s)
            x.state = s == GlobalMode.iconSize ? .on : .off
            zm.addItem(x)
        }
        size.submenu = zm
        m.addItem(size)
        let drives = mi("Show Drives on the Desktop", #selector(toggleDrives(_:)))
        drives.state = GlobalMode.showDrives ? .on : .off
        m.addItem(drives)
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Change Desktop Background", #selector(background(_:))))
        m.addItem(mi("Global PhotoLab Mode Settings", #selector(settings(_:))))
        return m
    }


    @objc private func openSel(_ s: Any?) { for it in selectedItems() { GlobalMode.open(it.path) } }
    @objc private func showSel(_ s: Any?) {
        guard let it = selectedItems().first else { return }
        if it.isFolder { GlobalMode.open(it.path) } else { GlobalMode.showInPhotoLab(it.path) }
    }
    @objc private func infoSel(_ s: Any?) { GlobalMode.getInfo(selectedItems().map { $0.path }) }
    @objc private func renameSel(_ s: Any?) { if let it = selectedItems().first { beginRename(it) } }
    @objc private func ejectSel(_ s: Any?) {
        for it in selectedItems() where it.isVolume { (NSApp.delegate as? AppDelegate)?.ejectVolume(it.path) }
    }
    @objc private func trashSel(_ s: Any?) {
        GlobalMode.shared.trash(selectedItems().filter { !$0.isVolume }.map { $0.path })
        selected = []
    }
    @objc func copy(_ sender: Any?) {
        let urls = selectedItems().map { URL(fileURLWithPath: $0.path) as NSURL }
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls)
    }
    @objc func paste(_ sender: Any?) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let src = urls.map { $0.path }.filter { Paths.parent($0) != GlobalMode.desktopFolder }
        guard !src.isEmpty else { NSSound.beep(); return }
        let at = slot(at: menuPoint), k = screenKey
        for p in src { GlobalMode.shared.wantSlot[Paths.lastComponent(p)] = (k, at) }
        GlobalMode.shared.transfer(src, into: GlobalMode.desktopFolder, move: false) { _ in GlobalMode.shared.reloadDesktop() }
    }
    @objc override func selectAll(_ sender: Any?) {
        selected = Set(items.map { $0.path })
        needsDisplay = true
    }
    @objc private func newFolder(_ s: Any?) {
        let at = slot(at: menuPoint), k = screenKey
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (p, rec) = try App.ops.createFolder(in: GlobalMode.desktopFolder)
                DispatchQueue.main.async {
                    GlobalMode.shared.registerUndo(rec)
                    App.log.info("GLOBAL new folder on the Desktop")
                    GlobalMode.shared.wantSlot[Paths.lastComponent(p)] = (k, at)
                    GlobalMode.shared.renameAfterLoad = p
                    GlobalMode.shared.reloadDesktop()
                }
            } catch {
                DispatchQueue.main.async { GlobalMode.message("New folder failed", "\(error)") }
            }
        }
    }
    @objc private func openDesktop(_ s: Any?) { GlobalMode.open(GlobalMode.desktopFolder) }
    /// Clean Up: this display's items packed into the first slots, in their present order.
    @objc private func cleanUp(_ s: Any?) {
        let order = items.sorted { a, b in
            let x = slotOf[a.key].map { $0.col * 10000 + $0.row } ?? Int.max
            let y = slotOf[b.key].map { $0.col * 10000 + $0.row } ?? Int.max
            return x < y
        }
        repack(order)
    }

    private func repack(_ order: [Item]) {
        slotOf = layout.place(order.map { $0.key }, saved: [:])
        var keep = GlobalMode.slots
        for (k, s) in slotOf { keep[k] = screenKey + "|" + s.key }
        GlobalMode.slots = keep
        needsDisplay = true
    }
    @objc private func cleanUpBy(_ s: NSMenuItem) {
        let k = s.representedObject as? String ?? "name"
        let attrs: (String) -> [FileAttributeKey: Any] = { (try? FileManager.default.attributesOfItem(atPath: $0)) ?? [:] }
        var sorted = items.filter { !$0.isVolume }
        switch k {
        case "kind": sorted.sort { (Paths.fileExtension($0.name), $0.name.lowercased()) < (Paths.fileExtension($1.name), $1.name.lowercased()) }
        case "modified":
            sorted.sort { ((attrs($0.path)[.modificationDate] as? Date) ?? .distantPast) > ((attrs($1.path)[.modificationDate] as? Date) ?? .distantPast) }
        case "size":
            sorted.sort { ((attrs($0.path)[.size] as? NSNumber)?.int64Value ?? 0) > ((attrs($1.path)[.size] as? NSNumber)?.int64Value ?? 0) }
        default: sorted.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        repack(items.filter { $0.isVolume } + sorted)
    }
    @objc private func iconSizeChosen(_ s: NSMenuItem) {
        if let n = s.representedObject as? Int {
            for d in GlobalMode.shared.desktops { d.view.forgetIcons() }
            GlobalMode.slots = [:]
            GlobalMode.iconSize = n
        }
    }
    @objc private func toggleDrives(_ s: Any?) { GlobalMode.showDrives = !GlobalMode.showDrives }
    @objc private func background(_ s: Any?) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.desktopscreeneffect") { NSWorkspace.shared.open(u) }
    }
    @objc private func settings(_ s: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.openSettings(nil)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        let chars = event.charactersIgnoringModifiers ?? ""
        if event.keyCode == 36 || event.keyCode == 76 {                       // Return: rename
            if selected.count == 1, let it = selectedItems().first, !it.isVolume { beginRename(it) }
        } else if cmd && (event.keyCode == 51 || event.keyCode == 117) {        // Cmd-Delete: Trash
            trashSel(nil)
        } else if cmd && (chars == "o" || event.keyCode == 125) {               // Cmd-O / Cmd-Down: open
            openSel(nil)
        } else if cmd && chars == "i" {
            infoSel(nil)
        } else if event.keyCode == 53 {                                         // Esc
            selected = []
            needsDisplay = true
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Rename in place

    private func beginRename(_ it: Item) {
        guard let s = slotOf[it.key] else { return }
        endRename(commit: true)
        let lr = labelRect(cellRect(s)).insetBy(dx: -8, dy: 0)
        let f = NSTextField(frame: NSRect(x: lr.minX, y: lr.minY, width: lr.width, height: 22))
        f.stringValue = it.name
        f.alignment = .center
        f.font = NSFont.systemFont(ofSize: 12)
        f.delegate = self
        f.focusRingType = .none
        addSubview(f)
        editor = f
        editing = it
        window?.makeKey()
        window?.makeFirstResponder(f)
        // the name without its extension selected, as Finder does
        let ext = Paths.fileExtension(it.name)
        let len = (it.isFolder || ext.isEmpty) ? (it.name as NSString).length : (it.name as NSString).length - (ext as NSString).length - 1
        f.currentEditor()?.selectedRange = NSRange(location: 0, length: max(0, len))
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { endRename(commit: true); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { endRename(commit: false); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { endRename(commit: true) }

    private func endRename(commit: Bool) {
        guard let f = editor, let it = editing else { return }
        editor = nil
        editing = nil
        let newName = f.stringValue.trimmingCharacters(in: .whitespaces)
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
        guard commit, !newName.isEmpty, newName != it.name else { return }
        if let why = FileOperations.nameProblem(newName) { GlobalMode.message("\u{201C}\(newName)\u{201D} can\u{2019}t be used", why); return }
        let old = it
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (p, rec) = try App.ops.rename(old.path, to: newName)
                DispatchQueue.main.async { [weak self] in
                    GlobalMode.shared.registerUndo(rec)
                    App.log.info("GLOBAL rename on the Desktop")
                    var s = GlobalMode.slots
                    if let k = s[old.key] { s[old.key] = nil; s[Paths.lastComponent(p)] = k; GlobalMode.slots = s }
                    self?.selected = [p]
                    GlobalMode.shared.reloadDesktop()
                }
            } catch {
                DispatchQueue.main.async { GlobalMode.message("\u{201C}\(old.name)\u{201D} could not be renamed", "\(error)") }
            }
        }
    }

    // MARK: Dragging out (and arranging)

    private func startDrag(_ event: NSEvent) {
        let sel = selectedItems()
        var dragItems: [NSDraggingItem] = []
        for it in sel {
            guard let s = slotOf[it.key] else { continue }
            let di = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: it.path) as NSURL)
            di.setDraggingFrame(iconRect(cellRect(s)), contents: icon(it))
            dragItems.append(di)
        }
        guard !dragItems.isEmpty else { return }
        let session = beginDraggingSession(with: dragItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        FileDrag.addFilenames(session.draggingPasteboard, sel.map { $0.path })
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? [.copy, .move, .generic] : FileDrag.toOtherApps
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragGrab = nil
        if operation.contains(.move) || operation.contains(.delete) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { GlobalMode.shared.reloadDesktop() }
        }
    }

    // MARK: Dropping in

    /// A drag from one of the Desktops (this display's or another's).
    private func desktopSource(_ info: NSDraggingInfo) -> GlobalDesktopView? {
        #if swift(>=4.2)
        return info.draggingSource as? GlobalDesktopView
        #else
        return info.draggingSource() as? GlobalDesktopView
        #endif
    }

    /// Where a drop at `p` goes: a folder or drive under the pointer (not one being dragged), else the Desktop.
    private func dropTarget(_ p: NSPoint, sources: [String]) -> (path: String, item: Item?) {
        if let it = item(at: p), it.isFolder, !sources.contains(it.path) { return (it.path, it) }
        return (GlobalMode.desktopFolder, nil)
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        let p = convert(FileDrag.location(info), from: nil)
        let sources = FileDrag.paths(info)
        let t = dropTarget(p, sources: sources)
        let hot = t.item?.path
        if hot != dropHighlight { dropHighlight = hot; needsDisplay = true }
        if desktopSource(info) != nil && t.item == nil { return .move }        // arranging the Desktop(s)
        return FileDrag.operation(info, sources: sources, dest: t.path)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropHighlight = nil; needsDisplay = true }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        dropHighlight = nil
        needsDisplay = true
        let p = convert(FileDrag.location(info), from: nil)
        let sources = FileDrag.paths(info)
        let t = dropTarget(p, sources: sources)
        let L = layout
        let at = slot(at: p)
        if let src = desktopSource(info), t.item == nil {
            // arranging (on this display, or brought over from another): the dragged items take new slots
            // here, keeping their places relative to each other
            let dragged = src.selectedItems()
            let moving = dragged.compactMap { it -> (name: String, from: DesktopSlot)? in
                guard let s = src.slotOfItem(it.key) else { return nil }
                return (it.key, s)
            }
            let movingKeys = Set(moving.map { $0.name })
            let others = Set(slotOf.filter { !movingKeys.contains($0.key) }.map { $0.value })
            let grabbed = src.dragGrab ?? moving.first?.from ?? at
            let new = L.move(moving, grabbed: grabbed, to: at, others: others)
            var s = GlobalMode.slots
            for (k, sl) in new { s[k] = screenKey + "|" + sl.key }
            GlobalMode.slots = s
            if src !== self { src.select([]) }
            selected = Set(dragged.map { $0.path })
            GlobalMode.shared.arrange()
            return true
        }
        let op = FileDrag.operation(info, sources: sources, dest: t.path)
        guard !op.isEmpty, !sources.isEmpty else { return false }
        if t.item == nil { for q in sources { GlobalMode.shared.wantSlot[Paths.lastComponent(q)] = (screenKey, at) } }
        GlobalMode.shared.transfer(sources, into: t.path, move: op == .move) { _ in GlobalMode.shared.reloadDesktop() }
        return true
    }
}

extension NSColor {
    /// The selection colour (selectedContentBackgroundColor from 10.14; alternateSelectedControlColor before).
    static var selectedContentBackgroundColorCompat: NSColor {
        if #available(macOS 10.14, *) { return .selectedContentBackgroundColor }
        return .alternateSelectedControlColor
    }
}

// MARK: - The dock

final class GlobalDockPanel: NSPanel {
    let view = GlobalDockView(frame: .zero)

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 80, height: 80), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        contentView = view
        view.panel = self
    }
    override var canBecomeKey: Bool { return false }
    override var canBecomeMain: Bool { return false }
}

final class GlobalDockView: NSView {
    struct Tile {
        let path: String         // "" = separator
        let title: String
        let kind: String         // "folder", "volume", "favorite", "recent", "trash", "sep"
    }

    weak var panel: GlobalDockPanel?
    private var tiles: [Tile] = []
    private var hover: Int?
    private var dropOn: Int?
    private var timer: Timer?
    private var shown = true
    private var hideAt: Date?
    private var trackingArea: NSTrackingArea?
    private let tileSize: CGFloat = 46
    private let pad: CGFloat = 8

    override var isFlipped: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private var vertical: Bool { return GlobalMode.dockEdge != "bottom" }
    static var trashPath: String { return Paths.join(NSHomeDirectory(), ".Trash") }

    func reload() {
        var t: [Tile] = []
        let home = NSHomeDirectory()
        t.append(Tile(path: home, title: "Home", kind: "folder"))
        t.append(Tile(path: GlobalMode.desktopFolder, title: "Desktop", kind: "folder"))
        let names = Prefs.favoriteNames
        for f in Prefs.favorites where f != home && f != GlobalMode.desktopFolder {
            t.append(Tile(path: f, title: names[f] ?? Paths.lastComponent(f), kind: "favorite"))
        }
        let vols = GlobalMode.volumes()
        if !vols.isEmpty {
            t.append(Tile(path: "", title: "", kind: "sep"))
            for v in vols { t.append(Tile(path: v, title: Paths.lastComponent(v), kind: "volume")) }
        }
        let rec = Prefs.recents.filter { r in !t.contains(where: { $0.path == r }) }.prefix(5)
        if !rec.isEmpty {
            t.append(Tile(path: "", title: "", kind: "sep"))
            for r in rec { t.append(Tile(path: r, title: Paths.lastComponent(r), kind: "recent")) }
        }
        t.append(Tile(path: "", title: "", kind: "sep"))
        t.append(Tile(path: GlobalDockView.trashPath, title: "Trash", kind: "trash"))
        tiles = t
        place()
        startTimer()
        needsDisplay = true
    }

    private func length() -> CGFloat {
        return tiles.reduce(pad) { $0 + ($1.kind == "sep" ? 12 : tileSize + 4) } + pad
    }

    private func screen() -> NSScreen? { return NSScreen.screens.first }

    /// The dock's frame when shown, and (auto-hide) when tucked away at the edge.
    private func frames() -> (shown: NSRect, hidden: NSRect)? {
        guard let s = screen() else { return nil }
        let vf = s.visibleFrame
        let thick = tileSize + pad * 2
        let len = min(length(), vertical ? vf.height - 20 : vf.width - 20)
        switch GlobalMode.dockEdge {
        case "bottom":
            let f = NSRect(x: vf.midX - len / 2, y: vf.minY + 4, width: len, height: thick)
            return (f, f.offsetBy(dx: 0, dy: -(thick + 6)))
        case "right":
            let f = NSRect(x: vf.maxX - thick - 4, y: vf.midY - len / 2, width: thick, height: len)
            return (f, f.offsetBy(dx: thick + 6, dy: 0))
        default:
            let f = NSRect(x: vf.minX + 4, y: vf.midY - len / 2, width: thick, height: len)
            return (f, f.offsetBy(dx: -(thick + 6), dy: 0))
        }
    }

    private func place() {
        guard let p = panel, let f = frames() else { return }
        shown = !GlobalMode.dockAutoHide
        p.setFrame(shown ? f.shown : f.hidden, display: true)
        p.alphaValue = shown ? 1 : 0
        p.orderFront(nil)
        if let t = trackingArea { removeTrackingArea(t) }
        let ta = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    private func show(_ on: Bool) {
        guard on != shown, let p = panel, let f = frames() else { return }
        shown = on
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            p.animator().setFrame(on ? f.shown : f.hidden, display: true)
            p.animator().alphaValue = on ? 1 : 0
        }, completionHandler: nil)
    }

    /// Auto-hide: the pointer at the dock's edge shows it; away from it (and no drag over it) hides it.
    private func startTimer() {
        timer?.invalidate()
        guard GlobalMode.dockAutoHide else { return }
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopTimer() { timer?.invalidate(); timer = nil }

    private func tick() {
        guard let f = frames(), let s = screen() else { return }
        let m = NSEvent.mouseLocation
        let sf = s.frame
        let atEdge: Bool
        switch GlobalMode.dockEdge {
        case "bottom": atEdge = m.y <= sf.minY + 2 && m.x >= f.shown.minX && m.x <= f.shown.maxX
        case "right": atEdge = m.x >= sf.maxX - 2 && m.y >= f.shown.minY && m.y <= f.shown.maxY
        default: atEdge = m.x <= sf.minX + 2 && m.y >= f.shown.minY && m.y <= f.shown.maxY
        }
        if atEdge { hideAt = nil; show(true); return }
        if shown {
            if f.shown.insetBy(dx: -24, dy: -24).contains(m) || dropOn != nil { hideAt = nil; return }
            if hideAt == nil { hideAt = Date().addingTimeInterval(0.6) }
            if let h = hideAt, Date() >= h { hideAt = nil; show(false) }
        }
    }

    // MARK: Layout and drawing

    private func rect(_ i: Int) -> NSRect {
        var pos = pad
        for k in 0..<i { pos += tiles[k].kind == "sep" ? 12 : tileSize + 4 }
        let len: CGFloat = tiles[i].kind == "sep" ? 12 : tileSize
        return vertical ? NSRect(x: pad, y: pos, width: tileSize, height: len) : NSRect(x: pos, y: pad, width: len, height: tileSize)
    }

    private func index(at p: NSPoint) -> Int? {
        for i in 0..<tiles.count where tiles[i].kind != "sep" && rect(i).insetBy(dx: -2, dy: -2).contains(p) { return i }
        return nil
    }

    private func icon(_ t: Tile) -> NSImage {
        if t.kind == "trash" {
            let full = ((try? FileManager.default.contentsOfDirectory(atPath: t.path))?.contains { !$0.hasPrefix(".") }) ?? false
            if let i = NSImage(named: full ? NSImage.trashFullName : NSImage.trashEmptyName) { return i }
        }
        return NSWorkspace.shared.icon(forFile: t.path)
    }

    override func draw(_ dirtyRect: NSRect) {
        let tm = ThemeManager.shared
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        tm.sidebar.withAlphaComponent(0.9).setFill()
        bg.fill()
        tm.separator.setStroke()
        bg.lineWidth = 1
        bg.stroke()
        for i in 0..<tiles.count {
            let r = rect(i)
            if tiles[i].kind == "sep" {
                tm.separator.setFill()
                (vertical ? NSRect(x: r.minX + 6, y: r.midY - 0.5, width: r.width - 12, height: 1)
                          : NSRect(x: r.midX - 0.5, y: r.minY + 6, width: 1, height: r.height - 12)).fill()
                continue
            }
            if hover == i || dropOn == i {
                (dropOn == i ? tm.accent.withAlphaComponent(0.4) : NSColor(white: 1, alpha: 0.12)).setFill()
                NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 8, yRadius: 8).fill()
            }
            icon(tiles[i]).draw(in: r.insetBy(dx: 3, dy: 3), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) {
        let i = index(at: convert(event.locationInWindow, from: nil))
        if i != hover {
            hover = i
            toolTip = i.map { tiles[$0].title }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
        GlobalMode.open(tiles[i].path)
    }

    private var menuTile: Tile?
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return nil }
        let t = tiles[i]
        menuTile = t
        let m = NSMenu()
        func add(_ title: String, _ a: Selector) { let x = NSMenuItem(title: title, action: a, keyEquivalent: ""); x.target = self; m.addItem(x) }
        add("Open \u{201C}\(t.title)\u{201D} in PhotoLab", #selector(openTile(_:)))
        if t.kind == "trash" { add("Empty Trash in Finder", #selector(emptyTrash(_:))) }
        if t.kind == "volume" { add("Eject \u{201C}\(t.title)\u{201D}", #selector(ejectTile(_:))) }
        if t.kind == "favorite" { add("Remove from the Sidebar\u{2019}s Favourites", #selector(removeFavorite(_:))) }
        m.addItem(NSMenuItem.separator())
        let e = NSMenuItem(title: "Dock Position", action: nil, keyEquivalent: "")
        let em = NSMenu()
        for (title, k) in [("Left", "left"), ("Bottom", "bottom"), ("Right", "right")] {
            let x = NSMenuItem(title: title, action: #selector(edgeChosen(_:)), keyEquivalent: "")
            x.target = self
            x.representedObject = k
            x.state = GlobalMode.dockEdge == k ? .on : .off
            em.addItem(x)
        }
        e.submenu = em
        m.addItem(e)
        let ah = NSMenuItem(title: "Hide Until the Pointer Reaches the Edge", action: #selector(toggleAutoHide(_:)), keyEquivalent: "")
        ah.target = self
        ah.state = GlobalMode.dockAutoHide ? .on : .off
        m.addItem(ah)
        return m
    }

    @objc private func openTile(_ s: Any?) { if let t = menuTile { GlobalMode.open(t.path) } }
    @objc private func ejectTile(_ s: Any?) { if let t = menuTile { (NSApp.delegate as? AppDelegate)?.ejectVolume(t.path) } }
    @objc private func emptyTrash(_ s: Any?) {
        // Emptying erases for good: left to Finder, which asks first.
        let script = NSAppleScript(source: "tell application \"Finder\" to empty trash")
        NSApp.activate(ignoringOtherApps: true)
        let a = ThemedAlert()
        a.messageText = "Empty the Trash?"
        a.informativeText = "Finder erases the items in the Trash for good. This can't be undone."
        _ = a.addButton(withTitle: "Empty Trash")
        _ = a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn {
            var err: NSDictionary?
            script?.executeAndReturnError(&err)
            App.log.info("GLOBAL Empty Trash asked of Finder\(err == nil ? "" : " - Finder refused")")
            needsDisplay = true
        }
    }
    @objc private func removeFavorite(_ s: Any?) {
        guard let t = menuTile else { return }
        Prefs.favorites = Prefs.favorites.filter { $0 != t.path }
        reload()
    }
    @objc private func edgeChosen(_ s: NSMenuItem) { if let k = s.representedObject as? String { GlobalMode.dockEdge = k } }
    @objc private func toggleAutoHide(_ s: Any?) { GlobalMode.dockAutoHide = !GlobalMode.dockAutoHide }

    // MARK: Drops

    private func dropOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        let i = index(at: convert(FileDrag.location(info), from: nil))
        if i != dropOn { dropOn = i; needsDisplay = true }
        guard let k = i else { return [] }
        let sources = FileDrag.paths(info)
        if sources.isEmpty { return [] }
        if tiles[k].kind == "trash" { return sources.contains { GlobalMode.isVolume($0) } ? [] : .move }
        return FileDrag.operation(info, sources: sources, dest: tiles[k].path)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { show(true); return dropOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return dropOperation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropOn = nil; needsDisplay = true }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let op = dropOperation(info)
        defer { dropOn = nil; needsDisplay = true }
        guard let k = dropOn ?? index(at: convert(FileDrag.location(info), from: nil)), !op.isEmpty else { return false }
        let sources = FileDrag.paths(info)
        if tiles[k].kind == "trash" {
            GlobalMode.shared.trash(sources)
        } else {
            GlobalMode.shared.transfer(sources, into: tiles[k].path, move: op == .move)
        }
        return true
    }
}
