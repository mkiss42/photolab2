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
        get { let v = d.integer(forKey: "globalIconSize"); return v >= 24 && v <= 128 ? v : 64 }
        set { d.set(newValue, forKey: "globalIconSize"); shared.reloadDesktop() }
    }
    /// alpha.84 (user): more small steps
    static let iconSizes = [24, 32, 40, 48, 56, 64, 80, 96, 128]
    /// "below", "left" or "right" of the icon (alpha.84)
    static var labelPosition: String {
        get { return d.string(forKey: "globalLabelPosition") ?? "below" }
        set { d.set(newValue, forKey: "globalLabelPosition"); for v in shared.desktops { v.view.needsDisplay = true }; shared.arrange() }
    }
    /// alpha.84 (user): the dock is optional
    static var dockShown: Bool {
        get { return d.object(forKey: "globalDockShown") == nil ? true : d.bool(forKey: "globalDockShown") }
        set { d.set(newValue, forKey: "globalDockShown"); shared.rebuildDock() }
    }
    /// Finder's "Sort By": "" = none (items stay where they are put), or name / kind / modified /
    /// created / size - then the Desktop keeps itself in that order.
    static var sortBy: String {
        get { return d.string(forKey: "globalSortBy") ?? "" }
        set { d.set(newValue, forKey: "globalSortBy"); shared.reloadDesktop() }
    }
    /// The dock's own items (alpha.84: movable; drag folders in to add, drag one out to remove).
    static var dockItems: [String] {
        get {
            if let a = d.array(forKey: "globalDockItems") as? [String] { return a }
            let home = NSHomeDirectory()
            return [home, desktopFolder] + Prefs.favorites.filter { $0 != home && $0 != desktopFolder }
        }
        set { d.set(newValue, forKey: "globalDockItems") }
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
        dock?.labels.orderOut(nil)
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
        if !GlobalMode.d.bool(forKey: "globalImportedFinder") {
            GlobalMode.d.set(true, forKey: "globalImportedFinder")
            importFinderArrangement(silently: true)
        }
        if !GlobalMode.sortBy.isEmpty { arrangeSorted(GlobalMode.sortBy); return }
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

    /// Sort By (not None): every item in that order, filling the main display (drives first, as Finder).
    private func arrangeSorted(_ key: String) {
        guard let main = desktops.first else { return }
        let order = allItems.filter { $0.isVolume } + GlobalMode.sorted(allItems.filter { !$0.isVolume }, by: key)
        let placed = main.view.layout.place(order.map { $0.key }, saved: [:])
        let k = main.view.screenKey
        var keep = GlobalMode.slots
        for (n, sl) in placed { keep[n] = k + "|" + sl.key }
        GlobalMode.slots = keep
        for d in desktops { d.view.show(d === main ? order : [], d === main ? placed : [:]) }
    }

    static func sorted(_ its: [DeskItem], by key: String) -> [DeskItem] {
        let fm = FileManager.default
        var attrs: [String: [FileAttributeKey: Any]] = [:]
        func a(_ p: String) -> [FileAttributeKey: Any] {
            if let x = attrs[p] { return x }
            let x = (try? fm.attributesOfItem(atPath: p)) ?? [:]
            attrs[p] = x
            return x
        }
        func date(_ p: String, _ k: FileAttributeKey) -> Date { return (a(p)[k] as? Date) ?? .distantPast }
        func size(_ p: String) -> Int64 { return (a(p)[.size] as? NSNumber)?.int64Value ?? 0 }
        let byName: (DeskItem, DeskItem) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        switch key {
        case "kind": return its.sorted { x, y in
            let kx = x.isFolder ? "" : Paths.fileExtension(x.name), ky = y.isFolder ? "" : Paths.fileExtension(y.name)
            return kx != ky ? kx < ky : byName(x, y)
        }
        case "modified": return its.sorted { date($0.path, .modificationDate) > date($1.path, .modificationDate) }
        case "created": return its.sorted { date($0.path, .creationDate) > date($1.path, .creationDate) }
        case "size": return its.sorted { size($0.path) > size($1.path) }
        default: return its.sorted(by: byName)
        }
    }

    /// alpha.84 (user): start from Finder's own arrangement - the icon positions Finder keeps in the
    /// Desktop folder's .DS_Store (read only) are turned into PhotoLab's places, on the display each was on.
    /// Drives have no saved position there; they keep theirs.
    @discardableResult
    func importFinderArrangement(silently: Bool) -> Int {
        guard let main = NSScreen.screens.first,
            let data = FileManager.default.contents(atPath: Paths.join(GlobalMode.desktopFolder, ".DS_Store")) else {
            if !silently { GlobalMode.message("Finder's arrangement could not be read", "The Desktop folder has no Finder arrangement saved. Nothing was changed.") }
            return 0
        }
        let pos = DSStore.iconPositions(data)
        var saved = GlobalMode.slots
        var taken: [String: Set<DesktopSlot>] = [:]
        var n = 0
        // Finder's positions: icon centres in points from the main display's top-left corner
        for it in allItems where !it.isVolume {
            guard let p = pos[it.name] else { continue }
            let gx = main.frame.minX + CGFloat(p.x), gy = main.frame.maxY - CGFloat(p.y)
            guard let d = desktops.first(where: { NSPointInRect(NSPoint(x: gx, y: gy), $0.view.screenFrame) }) ?? desktops.first else { continue }
            let local = NSPoint(x: gx - d.view.screenFrame.minX, y: d.view.screenFrame.maxY - gy)
            let want = d.view.slotAt(local)
            let k = d.view.screenKey
            guard let sl = d.view.layout.nearestFree(to: want, taken: taken[k] ?? []) else { continue }
            taken[k, default: []].insert(sl)
            saved[it.key] = k + "|" + sl.key
            n += 1
        }
        if n > 0 {
            // items Finder had no place for go after the others
            for it in allItems where !it.isVolume && pos[it.name] == nil { saved[it.key] = nil }
            GlobalMode.slots = saved
        }
        App.log.info("Finder's Desktop arrangement taken over: \(n) of \(allItems.count) item(s)")
        if !silently && n == 0 { GlobalMode.message("Finder's arrangement could not be used", "No item on the Desktop has a place saved by Finder. Nothing was changed.") }
        return n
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
        guard running, GlobalMode.dockShown else {
            dock?.view.stopTimer()
            dock?.labels.orderOut(nil)
            dock?.orderOut(nil)
            dock = nil
            return
        }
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
        if Lockdown.refuses(move: move) { return }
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

    // MARK: alpha.109 (user): the Desktop does what Finder's does - duplicate, alias, compress, folder with items

    /// Copies next to the originals ("name copy"), or - `into`/`at` - where they were dropped (Option-drag).
    func duplicate(_ paths: [String], into dir: String? = nil, slot: (String, DesktopSlot)? = nil) {
        guard !paths.isEmpty else { return }
        if Lockdown.refuses(.copy) { return }
        App.log.info("GLOBAL duplicate \(paths.count) item(s)")
        DispatchQueue.global(qos: .userInitiated).async {
            var made: [String] = []
            var r = BatchReport()
            for src in paths {
                let d = dir ?? Paths.parent(src)
                let name = Paths.lastComponent(src), ext = Paths.fileExtension(name)
                var isDir: ObjCBool = false
                _ = FileManager.default.fileExists(atPath: src, isDirectory: &isDir)
                let wanted = ext.isEmpty || isDir.boolValue ? "\(name) copy" : "\(Paths.baseName(name)) copy.\(ext)"
                let target = Paths.join(d, FileOperations.uniqueName(for: wanted, in: d))
                do {
                    let p = try App.ops.copyVerified(src, to: target)
                    made.append(p)
                    r.done.append((src, p))
                } catch let e as FileOpError { r.failed.append((src, e)) } catch { r.failed.append((src, FileOpError.refused("\(error)"))) }
            }
            DispatchQueue.main.async {
                if !made.isEmpty {
                    self.registerUndo(.copied(made))
                    if let sl = slot { for p in made { self.wantSlot[Paths.lastComponent(p)] = sl } }
                }
                if !r.failed.isEmpty { GlobalMode.report("Some items could not be duplicated", r) }
                self.reloadDesktop()
                NotificationCenter.default.post(name: .findFoldersChanged, object: nil, userInfo: ["folders": Array(Set(made.map { Paths.parent($0) }))])
            }
        }
    }

    /// Aliases next to the originals (Finder's Make Alias), or moved to `into` (Option-Cmd-drag onto a folder).
    func makeAliases(_ paths: [String], into dir: String? = nil, slot: (String, DesktopSlot)? = nil) {
        guard !paths.isEmpty else { return }
        App.log.info("GLOBAL make alias of \(paths.count) item(s)")
        var made: [String] = []
        for p in paths {
            do {
                let (a, rec) = try App.ops.makeAlias(p)
                registerUndo(rec)
                made.append(a)
            } catch {
                GlobalMode.message("Make Alias failed", "\(error)")
            }
        }
        if let d = dir, !made.isEmpty, made.contains(where: { Paths.parent($0) != d }) {
            transfer(made, into: d, move: true) { _ in self.reloadDesktop() }
            return
        }
        if let sl = slot { for a in made { wantSlot[Paths.lastComponent(a)] = sl } }
        reloadDesktop()
    }

    func compress(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        App.log.info("GLOBAL compress \(paths.count) item(s)")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (_, rec) = try App.ops.compress(paths)
                DispatchQueue.main.async { self.registerUndo(rec); self.reloadDesktop() }
            } catch {
                DispatchQueue.main.async { GlobalMode.message("Compress failed", "\(error)") }
            }
        }
    }

    /// New Folder with Selection: a folder next to the items with the items moved into it.
    func newFolderWithItems(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let dir = Paths.parent(paths[0])
        guard paths.allSatisfyCompat({ Paths.parent($0) == dir }) else { NSSound.beep(); return }
        if Lockdown.refuses(move: true) { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (f, rec) = try App.ops.createFolder(in: dir, name: "New Folder With Items")
                let r = App.ops.move(paths, into: f, choose: { _ in .keepBoth })
                DispatchQueue.main.async {
                    self.registerUndo(rec)
                    if let u = r.undo { self.registerUndo(u) }
                    if !r.failed.isEmpty { GlobalMode.report("Some items could not be moved", r) }
                    self.renameAfterLoad = f
                    self.reloadDesktop()
                }
            } catch {
                DispatchQueue.main.async { GlobalMode.message("New folder failed", "\(error)") }
            }
        }
    }

    func trash(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        if Lockdown.refuses(.delete) { return }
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
        let h = UndoHistory.shared.add(record)       // alpha.142: also in Edit > Undo History
        undo.registerUndo(withTarget: self) { t in t.performUndo(record, name: name, history: h.id, generation: h.generation) }
        undo.setActionName(name)
    }

    private func performUndo(_ record: UndoRecord, name: String, history: Int, generation: Int) {
        if !UndoHistory.shared.isCurrent(history, generation: generation) {
            GlobalMode.message("\(name) was already undone or redone", "It was done from Edit > Undo History. Nothing was changed.")
            return
        }
        do {
            let redo = try App.ops.undo(record)
            let g = UndoHistory.shared.flipped(history, next: redo)
            if let r = redo {
                undo.registerUndo(withTarget: self) { t in t.performUndo(r, name: name, history: history, generation: g) }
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
        ignoresMouseEvents = false      // alpha.84: every click on the Desktop is PhotoLab's (with the drawn tint)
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
    // alpha.103 (user, dangerous): the Desktop becomes the main window when clicked (as Finder's), so menu
    // commands that act on "the selection" (File > Move to Trash...) look no further than the Desktop and
    // never reach a PhotoLab window's selection behind it.
    override var canBecomeMain: Bool { return true }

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
        // alpha.102 (user: the selection box was still not smooth): the view draws into a layer and the box is
        // a layer of its own on top - moving it is only compositing; the icons are drawn again only where
        // their selection changes.
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.drawsAsynchronously = true
        bandLayer.fillColor = NSColor(white: 1, alpha: 0.12).cgColor
        bandLayer.strokeColor = NSColor(white: 1, alpha: 0.55).cgColor
        bandLayer.lineWidth = 1
        bandLayer.isHidden = true
        bandLayer.actions = ["path": NSNull(), "hidden": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(bandLayer)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private let bandLayer = CAShapeLayer()
    private var bandHits: [(path: String, icon: NSRect, text: NSRect, dirty: NSRect)] = []
    private func showBand(_ r: NSRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let r = r {
            if bandLayer.superlayer == nil { layer?.addSublayer(bandLayer) }
            bandLayer.zPosition = 10
            bandLayer.path = CGPath(rect: r.insetBy(dx: 0.5, dy: 0.5), transform: nil)
            bandLayer.isHidden = false
        } else {
            bandLayer.isHidden = true
        }
        CATransaction.commit()
    }

    // MARK: Geometry

    private var iconSize: CGFloat { return CGFloat(GlobalMode.iconSize) }
    /// alpha.84 (user): names in full, under the icon or to its left or right.
    private var side: Bool { return GlobalMode.labelPosition != "below" }
    private var font: NSFont { return NSFont.systemFont(ofSize: iconSize >= 56 ? 12 : 11, weight: .medium) }
    private var labelWidth: CGFloat { return side ? 160 : max(iconSize + 40, 100) }
    private var nameSizes: [String: NSSize] = [:]
    private var nameSizesFor = ""

    private func nameAttrs(_ color: NSColor = .white) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.alignment = GlobalMode.labelPosition == "left" ? .right : (side ? .left : .center)
        para.lineBreakMode = .byWordWrapping
        return [.font: font, .paragraphStyle: para, .foregroundColor: color]
    }

    /// A name's size written out in full at the label width.
    private func nameSize(_ name: String) -> NSSize {
        let sig = "\(labelWidth)|\(font.pointSize)|\(GlobalMode.labelPosition)"
        if sig != nameSizesFor { nameSizes.removeAll(); nameSizesFor = sig }
        if let z = nameSizes[name] { return z }
        let r = (name as NSString).boundingRect(with: NSSize(width: labelWidth, height: 10_000), options: [.usesLineFragmentOrigin], attributes: nameAttrs())
        let z = NSSize(width: min(labelWidth, ceil(r.width)), height: ceil(r.height))
        nameSizes[name] = z
        return z
    }

    /// The tallest name on the Desktop (every display uses the same grid).
    private var tallestName: CGFloat {
        var h: CGFloat = 16
        for it in GlobalMode.shared.allItems { h = max(h, nameSize(it.name).height) }
        return min(h, max(60, area.height / 3))
    }

    private var cell: NSSize {
        let t = tallestName
        return side ? NSSize(width: iconSize + labelWidth + 22, height: max(iconSize + 10, t + 10))
                    : NSSize(width: labelWidth + 10, height: iconSize + 14 + t + 6)
    }
    /// The usable area (below the menu bar, clear of the system Dock), in this view's coordinates.
    private var area: NSRect {
        let x = visibleFrame.minX - screenFrame.minX
        let y = screenFrame.maxY - visibleFrame.maxY
        return NSRect(x: x, y: y, width: visibleFrame.width, height: visibleFrame.height)
    }
    var layout: DesktopLayout {
        let c = cell
        return DesktopLayout(width: Double(max(area.width, 100)), height: Double(max(area.height, 100)),
                             cellWidth: Double(c.width), cellHeight: Double(c.height), margin: 12)
    }
    private func cellRect(_ s: DesktopSlot) -> NSRect {
        let o = layout.origin(s), c = cell
        return NSRect(x: area.minX + CGFloat(o.x), y: area.minY + CGFloat(o.y), width: c.width, height: c.height)
    }
    private func iconRect(_ c: NSRect) -> NSRect {
        switch GlobalMode.labelPosition {
        case "left": return NSRect(x: c.maxX - 6 - iconSize, y: c.midY - iconSize / 2, width: iconSize, height: iconSize)
        case "right": return NSRect(x: c.minX + 6, y: c.midY - iconSize / 2, width: iconSize, height: iconSize)
        default: return NSRect(x: c.midX - iconSize / 2, y: c.minY + 4, width: iconSize, height: iconSize)
        }
    }
    /// Where an item's whole name is written.
    private func textRect(_ it: Item, _ c: NSRect) -> NSRect {
        let z = nameSize(it.name), ir = iconRect(c)
        switch GlobalMode.labelPosition {
        case "left": return NSRect(x: ir.minX - 8 - z.width, y: c.midY - z.height / 2, width: z.width, height: z.height)
        case "right": return NSRect(x: ir.maxX + 8, y: c.midY - z.height / 2, width: z.width, height: z.height)
        default: return NSRect(x: c.midX - z.width / 2, y: ir.maxY + 5, width: z.width, height: z.height)
        }
    }
    private func item(at p: NSPoint) -> Item? {
        for it in items {
            guard let s = slotOf[it.key] else { continue }
            let c = cellRect(s)
            if iconRect(c).insetBy(dx: -4, dy: -4).contains(p) || textRect(it, c).insetBy(dx: -4, dy: -2).contains(p) { return it }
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
        let i = CustomIcons.shared.icon(forPath: it.path, isDirectory: it.isFolder)
            ?? (it.isFolder ? nil : CustomIcons.shared.aliasIcon(forPath: it.path))      // alpha.102: aliases too
            ?? NSWorkspace.shared.icon(forFile: it.path)
        icons[it.path] = i
        if !it.isFolder && PhotoFormats.isImage(it.name) && !thumbsAsked.contains(it.path) {
            thumbsAsked.insert(it.path)
            let p = it.path, px = Int(iconSize * 2)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let cg = ImageMeta.thumbnail(path: p, maxPixels: px, way: .own) else { return }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                DispatchQueue.main.async { self?.icons[p] = img; self?.redraw(p) }
            }
        }
        return i
    }

    func forgetIcons() { icons.removeAll(); thumbsAsked.removeAll(); sized.removeAll() }

    /// alpha.98 (user: dragging icons and the selection box were jerky): each icon drawn once at the size it
    /// is shown, then reused - not a full-size icon (1024 px) scaled down at every redraw.
    private var sized: [String: NSImage] = [:]
    private func sizedIcon(_ it: Item, _ box: NSRect) -> (NSImage, NSRect) {
        let img = icon(it)
        let sz = img.size
        var r = box
        if sz.width > 0 && sz.height > 0 {
            let k = min(box.width / sz.width, box.height / sz.height)
            r = NSRect(x: box.midX - sz.width * k / 2, y: box.midY - sz.height * k / 2, width: sz.width * k, height: sz.height * k)
        }
        let key = "\(it.path)|\(Int(r.width))x\(Int(r.height))|\(ObjectIdentifier(img).hashValue)"
        if let s = sized[key] { return (s, r) }
        let scale = window?.backingScaleFactor ?? 2
        let pw = max(1, Int(r.width * scale)), ph = max(1, Int(r.height * scale))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return (img, r) }
        rep.size = r.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: NSRect(origin: .zero, size: r.size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: r.size)
        out.addRepresentation(rep)
        if sized.count > 2000 { sized.removeAll() }
        sized[key] = out
        return (out, r)
    }

    /// Redraw one item's place only.
    private func redraw(_ path: String?) {
        guard let p = path, let it = items.first(where: { $0.path == p }), let sl = slotOf[it.key] else { return }
        let c = cellRect(sl)
        setNeedsDisplay(c.union(textRect(it, c)).insetBy(dx: -8, dy: -8))
    }

    override func draw(_ dirtyRect: NSRect) {
        // alpha.84: not quite clear - a window's fully clear parts let clicks through to whatever is
        // behind, and the Desktop must take every click (deselecting, drag-selecting, its menu).
        NSColor(white: 0, alpha: 0.004).set()
        dirtyRect.fill(using: .copy)
        let tm = ThemeManager.shared
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.85)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2.5
        for it in items {
            guard let s = slotOf[it.key] else { continue }
            let c = cellRect(s)
            let tr = textRect(it, c)
            if !c.union(tr).intersects(dirtyRect) { continue }
            if liveHidden.contains(it.path) { continue }      // alpha.103: shown by its moving layer
            let sel = selected.contains(it.path), hot = dropHighlight == it.path
            let ir = iconRect(c)
            if sel || hot {
                (hot ? tm.accent.withAlphaComponent(0.35) : NSColor(white: 0, alpha: 0.32)).setFill()
                NSBezierPath(roundedRect: ir.insetBy(dx: -4, dy: -4), xRadius: 6, yRadius: 6).fill()
            }
            // the picture, keeping its proportions inside the icon square (drawn ready-sized, see sizedIcon)
            let (img, r) = sizedIcon(it, ir)
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if editing?.path == it.path { continue }
            // the whole name, white with a shadow (or on the selection colour)
            var attrs = nameAttrs()
            if sel {
                NSColor.selectedContentBackgroundColorCompat.setFill()
                NSBezierPath(roundedRect: tr.insetBy(dx: -4, dy: -1), xRadius: 4, yRadius: 4).fill()
            } else {
                attrs[.shadow] = shadow
            }
            (it.name as NSString).draw(with: tr, options: [.usesLineFragmentOrigin], attributes: attrs)
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        // alpha.98: PhotoLab becomes the active app, so the Desktop gets its keys (Space, Cmd-Delete, Return)
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKey()
        window?.makeMain()
        window?.makeFirstResponder(self)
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
            } else if FastPreview.shared.showsExternal && selected.count == 1 {
                let order = readingOrder().compactMap { entry($0) }   // the preview follows
                FastPreview.shared.showExternal(order, index: order.firstIndex { $0.path == it.path } ?? 0)
            }
        } else {
            downItem = nil
            bandStart = p
            bandBase = flags.contains(.command) || flags.contains(.shift) ? selected : []
            selected = bandBase
            band = NSRect(origin: p, size: .zero)
            bandHits = []
            showBand(nil)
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
            beginLive(at: downPoint)
            mouseDragged(with: event)
            return
        }
        if live != nil {
            // alpha.103: the icons follow the pointer as layers (no drag session) while it is over the Desktop;
            // over any other window (PhotoLab, Finder, the Dock) it becomes a real drag
            let over = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            if let w = window, over != w.windowNumber && over > 0 {
                let shift = NSPoint(x: p.x - (live?.start.x ?? p.x), y: p.y - (live?.start.y ?? p.y))
                endLive()
                startDrag(event, shift: shift)
                return
            }
            moveLive(to: p)
            return
        }
        if band != nil {
            let r = NSRect(x: min(p.x, bandStart.x), y: min(p.y, bandStart.y), width: abs(p.x - bandStart.x), height: abs(p.y - bandStart.y))
            band = r
            showBand(r)                                   // the box: a layer, nothing redrawn for it
            if bandHits.isEmpty {
                // alpha.103: each item's areas worked out once per box, not at every mouse move
                for it in items {
                    guard let sl = slotOf[it.key] else { continue }
                    let c = cellRect(sl), tr = textRect(it, c)
                    bandHits.append((it.path, iconRect(c), tr, c.union(tr).insetBy(dx: -8, dy: -8)))
                }
            }
            var s = bandBase
            var changed: [NSRect] = []
            for h in bandHits {
                if r.intersects(h.icon) || r.intersects(h.text) { s.insert(h.path) }
                if s.contains(h.path) != selected.contains(h.path) { changed.append(h.dirty) }
            }
            if !changed.isEmpty {
                selected = s
                for c in changed { setNeedsDisplay(c) }   // only items whose selection changed
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if band != nil { band = nil; showBand(nil); bandHits = [] }
        downItem = nil
        if live != nil {
            let p = convert(event.locationInWindow, from: nil)
            let paths = selectedItems().map { $0.path }
            endLive()
            let f = event.modifierFlags
            dropLive(paths, at: p, copy: f.contains(.option) && !f.contains(.command),
                     forceMove: f.contains(.command) && !f.contains(.option), alias: f.contains(.option) && f.contains(.command))
        }
    }

    // MARK: Moving icons on the Desktop (alpha.103, user: "should feel totally native")

    private var live: (layers: [(CALayer, NSRect)], start: NSPoint)?
    private var liveHidden = Set<String>()          // drawn by the moving layers meanwhile

    private func beginLive(at start: NSPoint) {
        let scale = window?.backingScaleFactor ?? 2
        var ls: [(CALayer, NSRect)] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for it in selectedItems() {
            guard let sl = slotOf[it.key], ls.count < 60 else { continue }
            let (pic, box) = dragPicture(it, cellRect(sl))
            let l = CALayer()
            l.contents = GlobalDesktopView.bitmap(pic, scale: scale) ?? pic
            l.contentsScale = scale
            l.frame = box
            l.opacity = 0.8
            l.zPosition = 5
            l.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull()]
            layer?.addSublayer(l)
            ls.append((l, box))
        }
        CATransaction.commit()
        live = (ls, start)
        liveHidden = selected
        for q in liveHidden { redraw(q) }
        App.log.info("GLOBAL moving \(ls.count) icon(s) on the Desktop")
    }

    private func moveLive(to p: NSPoint) {
        guard let l = live else { return }
        liveCursor(NSEvent.modifierFlags)
        let dx = p.x - l.start.x, dy = p.y - l.start.y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, box) in l.layers { layer.frame = box.offsetBy(dx: dx, dy: dy) }
        CATransaction.commit()
        // a folder or drive under the pointer lights up (not one being moved)
        var hot: String? = nil
        if let it = item(at: p), it.isFolder, !liveHidden.contains(it.path) { hot = it.path }
        if hot != dropHighlight { let was = dropHighlight; dropHighlight = hot; redraw(was); redraw(hot) }
    }

    /// A picture rendered at the screen's resolution (sharp in a layer).
    static func bitmap(_ img: NSImage, scale: CGFloat) -> CGImage? {
        let pw = max(1, Int(img.size.width * scale)), ph = max(1, Int(img.size.height * scale))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = img.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(origin: .zero, size: img.size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    private func endLive() {
        guard let l = live else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, _) in l.layers { layer.removeFromSuperlayer() }
        CATransaction.commit()
        live = nil
        NSCursor.arrow.set()
        let was = liveHidden
        liveHidden = []
        for q in was { redraw(q) }
        let hot = dropHighlight
        dropHighlight = nil
        redraw(hot)
    }

    /// Let go on the Desktop: onto a folder or drive = into it (moved on the same volume, else copied;
    /// Option copies); anywhere else = the icons take their new places.
    /// alpha.109 (user): the keys work as in Finder while moving - Option copies (on the Desktop: copies placed
    /// where let go), Command moves (also to another volume), Option-Command makes aliases.
    private func dropLive(_ paths: [String], at p: NSPoint, copy: Bool, forceMove: Bool = false, alias: Bool = false) {
        let files = paths.filter { pp in !items.contains(where: { $0.path == pp && $0.isVolume }) }
        if let it = item(at: p), it.isFolder, !paths.contains(it.path) {
            if alias { GlobalMode.shared.makeAliases(files, into: it.path); return }
            let sameVolume = files.allSatisfyCompat { VolumeRegistry.volumeRoot($0) == VolumeRegistry.volumeRoot(it.path) }
            let move = forceMove || (sameVolume && !copy)
            GlobalMode.shared.transfer(files, into: it.path, move: move) { _ in GlobalMode.shared.reloadDesktop() }
            return
        }
        let sl = slot(at: p)
        if alias { GlobalMode.shared.makeAliases(files, slot: (screenKey, sl)); dragGrab = nil; return }
        if copy { GlobalMode.shared.duplicate(files, into: GlobalMode.desktopFolder, slot: (screenKey, sl)); dragGrab = nil; return }
        arrange(from: self, at: sl)
        dragGrab = nil
    }

    override func flagsChanged(with event: NSEvent) {
        if live != nil { liveCursor(event.modifierFlags) }
        super.flagsChanged(with: event)
    }

    /// The pointer shows what letting go will do (green + copy, curved arrow alias), as in Finder.
    private func liveCursor(_ f: NSEvent.ModifierFlags) {
        if f.contains(.option) && f.contains(.command) { NSCursor.dragLink.set() }
        else if f.contains(.option) { NSCursor.dragCopy.set() }
        else { NSCursor.arrow.set() }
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
        // alpha.109 (user): Finder's item menu
        if sel.count == 1 && !sel[0].isFolder && !sel[0].isVolume {
            let ow = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            ow.submenu = openWithMenu(sel[0].path)
            m.addItem(ow)
        }
        if sel.count == 1, isAlias(sel[0].path) { m.addItem(mi("Show Original", #selector(showOriginal(_:)))) }
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Get Info", #selector(infoSel(_:))))
        if sel.count == 1 && !sel[0].isVolume { m.addItem(mi("Rename", #selector(renameSel(_:)))) }
        let files = !sel.contains(where: { $0.isVolume })
        if files {
            m.addItem(mi(sel.count == 1 ? "Compress \u{201C}\(sel[0].name)\u{201D}" : "Compress \(sel.count) Items", #selector(compressSel(_:))))
            m.addItem(mi("Duplicate", #selector(duplicateSel(_:))))
            m.addItem(mi("Make Alias", #selector(aliasSel(_:))))
            m.addItem(mi("Quick Look", #selector(quickLookSel(_:))))
            if sel.count > 1 { m.addItem(mi("New Folder with Selection (\(sel.count) Items)", #selector(folderWithSel(_:)))) }
        }
        m.addItem(NSMenuItem.separator())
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
    /// alpha.84 (user): the Desktop's right-click menu follows Finder's.
    private func desktopMenu(at p: NSPoint) -> NSMenu {
        menuPoint = p
        let m = NSMenu()
        m.addItem(mi("New Folder", #selector(newFolder(_:))))
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Get Info", #selector(desktopInfo(_:))))
        m.addItem(NSMenuItem.separator())
        let paste = mi("Paste Item", #selector(paste(_:)))
        paste.isEnabled = NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        m.autoenablesItems = false
        m.addItem(paste)
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Change Desktop Background", #selector(background(_:))))
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Clean Up", #selector(cleanUp(_:))))
        let byItem = NSMenuItem(title: "Clean Up By", action: nil, keyEquivalent: "")
        let bm = NSMenu()
        for (t, k) in [("Name", "name"), ("Kind", "kind"), ("Date Modified", "modified"), ("Date Created", "created"), ("Size", "size")] {
            bm.addItem(mi(t, #selector(cleanUpBy(_:)), k))
        }
        byItem.submenu = bm
        m.addItem(byItem)
        let sortItem = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        let sm = NSMenu()
        for (t, k) in [("None", ""), ("Name", "name"), ("Kind", "kind"), ("Date Modified", "modified"), ("Date Created", "created"), ("Size", "size")] {
            let x = mi(t, #selector(sortChosen(_:)), k)
            x.state = GlobalMode.sortBy == k ? .on : .off
            sm.addItem(x)
            if k.isEmpty { sm.addItem(NSMenuItem.separator()) }
        }
        sortItem.submenu = sm
        m.addItem(sortItem)
        m.addItem(mi("Use Finder\u{2019}s Arrangement", #selector(useFinderArrangement(_:))))
        m.addItem(NSMenuItem.separator())
        // Show View Options: Finder's panel holds icon size, label position and what shows
        let vo = NSMenuItem(title: "Show View Options", action: nil, keyEquivalent: "")
        let om = NSMenu()
        let size = NSMenuItem(title: "Icon Size", action: nil, keyEquivalent: "")
        let zm = NSMenu()
        for s in GlobalMode.iconSizes {
            let x = mi("\(s) points", #selector(iconSizeChosen(_:)), s)
            x.state = s == GlobalMode.iconSize ? .on : .off
            zm.addItem(x)
        }
        size.submenu = zm
        om.addItem(size)
        let lp = NSMenuItem(title: "Names", action: nil, keyEquivalent: "")
        let lm = NSMenu()
        for (t, k) in [("Below the Icons", "below"), ("Left of the Icons", "left"), ("Right of the Icons", "right")] {
            let x = mi(t, #selector(labelChosen(_:)), k)
            x.state = GlobalMode.labelPosition == k ? .on : .off
            lm.addItem(x)
        }
        lp.submenu = lm
        om.addItem(lp)
        let drives = mi("Show Drives and Shares", #selector(toggleDrives(_:)))
        drives.state = GlobalMode.showDrives ? .on : .off
        om.addItem(drives)
        let dockI = mi("Show the PhotoLab Dock", #selector(toggleDock(_:)))
        dockI.state = GlobalMode.dockShown ? .on : .off
        om.addItem(dockI)
        om.addItem(NSMenuItem.separator())
        om.addItem(mi("Global PhotoLab Mode Settings", #selector(settings(_:))))
        vo.submenu = om
        m.addItem(vo)
        m.addItem(NSMenuItem.separator())
        m.addItem(mi("Open the Desktop in PhotoLab", #selector(openDesktop(_:))))
        return m
    }

    @objc private func desktopInfo(_ s: Any?) { GlobalMode.getInfo([GlobalMode.desktopFolder]) }
    @objc private func sortChosen(_ s: NSMenuItem) { GlobalMode.sortBy = s.representedObject as? String ?? "" }
    @objc private func labelChosen(_ s: NSMenuItem) { if let k = s.representedObject as? String { GlobalMode.labelPosition = k } }
    @objc private func toggleDock(_ s: Any?) { GlobalMode.dockShown = !GlobalMode.dockShown }
    @objc private func useFinderArrangement(_ s: Any?) {
        GlobalMode.sortBy = ""
        if GlobalMode.shared.importFinderArrangement(silently: false) > 0 { GlobalMode.shared.arrange() }
    }
    fileprivate func slotAt(_ p: NSPoint) -> DesktopSlot { return slot(at: p) }

    @objc private func openSel(_ s: Any?) { for it in selectedItems() { GlobalMode.open(it.path) } }

    // alpha.109: Finder's item commands on the Desktop
    private var fileSelection: [String] { return selectedItems().filter { !$0.isVolume }.map { $0.path } }
    @objc private func duplicateSel(_ s: Any?) { GlobalMode.shared.duplicate(fileSelection) }
    @objc private func aliasSel(_ s: Any?) { GlobalMode.shared.makeAliases(fileSelection) }
    @objc private func compressSel(_ s: Any?) { GlobalMode.shared.compress(fileSelection) }
    @objc private func folderWithSel(_ s: Any?) { GlobalMode.shared.newFolderWithItems(fileSelection) }
    @objc private func quickLookSel(_ s: Any?) { togglePreview() }
    @objc private func pasteMove(_ s: Any?) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let src = urls.map { $0.path }.filter { Paths.parent($0) != GlobalMode.desktopFolder }
        guard !src.isEmpty else { NSSound.beep(); return }
        GlobalMode.shared.transfer(src, into: GlobalMode.desktopFolder, move: true) { _ in GlobalMode.shared.reloadDesktop() }
    }
    private func isAlias(_ p: String) -> Bool {
        return (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true
    }
    @objc private func showOriginal(_ s: Any?) {
        guard let p = selectedItems().first?.path,
            let t = try? URL(resolvingAliasFileAt: URL(fileURLWithPath: p), options: [.withoutUI, .withoutMounting]) else { NSSound.beep(); return }
        GlobalMode.showInPhotoLab(t.path)
    }
    private func openWithMenu(_ path: String) -> NSMenu {
        let m = NSMenu()
        let apps = (LSCopyApplicationURLsForURL(URL(fileURLWithPath: path) as CFURL, .all)?.takeRetainedValue() as? [URL]) ?? []
        let def = NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: path))
        var list = apps.map { $0.path }
        if let d = def?.path { list.removeAll { $0 == d }; list.insert(d, at: 0) }
        for (i, a) in list.prefix(20).enumerated() {
            let x = mi(Paths.baseName(Paths.lastComponent(a)) + (i == 0 && def != nil ? " (default)" : ""), #selector(openWith(_:)), [path, a])
            x.image = IconCache.shared.icon(forPath: a)
            m.addItem(x)
            if i == 0 && def != nil && list.count > 1 { m.addItem(NSMenuItem.separator()) }
        }
        if list.isEmpty { m.addItem(NSMenuItem(title: "No application", action: nil, keyEquivalent: "")) }
        return m
    }
    @objc private func openWith(_ s: NSMenuItem) {
        guard let v = s.representedObject as? [String], v.count == 2 else { return }
        NSWorkspace.shared.openFile(v[0], withApplication: v[1])
    }

    /// Finder's type-to-select: typing a name's first letters selects it (the letters within a second).
    private var typed = ""
    private var typedAt = Date.distantPast
    private func typeSelect(_ chars: String) {
        if Date().timeIntervalSince(typedAt) > 1 { typed = "" }
        typedAt = Date()
        typed += chars.lowercased()
        let byName = items.filter { slotOf[$0.key] != nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard let hit = byName.first(where: { $0.name.lowercased() >= typed }) ?? byName.last else { return }
        let was = selected
        selected = [hit.path]
        for q in was { redraw(q) }
        redraw(hit.path)
    }
    /// Tab / Shift-Tab: the next / previous item by name.
    private func tabSelect(back: Bool) {
        let byName = items.filter { slotOf[$0.key] != nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !byName.isEmpty else { return }
        let cur = selectedItems().first.flatMap { c in byName.firstIndex { $0.path == c.path } }
        let i = cur.map { (back ? $0 - 1 + byName.count : $0 + 1) % byName.count } ?? 0
        let was = selected
        selected = [byName[i].path]
        for q in was { redraw(q) }
        redraw(byName[i].path)
    }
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
        if FastPreview.shared.copySelectedText() { return }   // alpha.122: text selected in the preview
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
        if !GlobalMode.sortBy.isEmpty { UserDefaults.standard.set("", forKey: "globalSortBy") }   // Clean Up ends Sort By
        slotOf = layout.place(order.map { $0.key }, saved: [:])
        var keep = GlobalMode.slots
        for (k, s) in slotOf { keep[k] = screenKey + "|" + s.key }
        GlobalMode.slots = keep
        needsDisplay = true
    }
    @objc private func cleanUpBy(_ s: NSMenuItem) {
        let k = s.representedObject as? String ?? "name"
        let attrs: (String) -> [FileAttributeKey: Any] = { (try? FileManager.default.attributesOfItem(atPath: $0)) ?? [:] }
        _ = attrs
        repack(items.filter { $0.isVolume } + GlobalMode.sorted(items.filter { !$0.isVolume }, by: k))
    }
    @objc private func iconSizeChosen(_ s: NSMenuItem) {
        if let n = s.representedObject as? Int {
            for d in GlobalMode.shared.desktops { d.view.forgetIcons() }
            GlobalMode.iconSize = n          // alpha.84: places are kept (column, row)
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

    /// alpha.103 (user, dangerous): Cmd-Delete on the Desktop sent the selection of a PhotoLab window to the
    /// Trash - the menu's Move to Trash went to that window. While the Desktop is the key window its own
    /// keys come here first and never reach another window: Cmd-Delete, Cmd-O, Cmd-I, Cmd-C, Cmd-A.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, editor == nil else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && (event.keyCode == 51 || event.keyCode == 117) { trashSel(nil); return true }
        if flags == .command && ch == "o" { openSel(nil); return true }
        if flags == .command && ch == "i" { infoSel(nil); return true }
        if flags == .command && ch == "c" { copy(nil); return true }
        if flags == .command && ch == "a" { selectAllItems(); return true }
        // alpha.109 (user): Finder's other Desktop keys
        if flags == .command && ch == "d" { duplicateSel(nil); return true }
        if (flags == .command && ch == "l") || (flags == [.command, .control] && ch == "a") { aliasSel(nil); return true }
        if flags == .command && ch == "v" { menuPoint = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil); paste(nil); return true }
        if flags == [.command, .option] && ch == "v" { pasteMove(nil); return true }
        if flags == [.command, .shift] && ch == "n" { menuPoint = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil); newFolder(nil); return true }
        if flags == [.command, .control] && ch == "n" { folderWithSel(nil); return true }
        if flags == .command && ch == "e" {
            if selectedItems().contains(where: { $0.isVolume }) { ejectSel(nil) } else { NSSound.beep() }
            return true
        }
        if flags == .command && ch == "r", selectedItems().count == 1, let p = selectedItems().first?.path, isAlias(p) { showOriginal(nil); return true }
        if flags == .command && ch == "y" { togglePreview(); return true }
        return super.performKeyEquivalent(with: event)
    }

    private func selectAllItems() {
        selected = Set(items.map { $0.path })
        needsDisplay = true
    }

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
        } else if event.keyCode == 49 && !cmd {                                 // Space: the preview
            togglePreview()
        } else if !cmd && [123, 124, 125, 126].contains(event.keyCode) {        // arrows: move between items
            moveSelection(event.keyCode, extend: event.modifierFlags.contains(.shift))
        } else if event.keyCode == 53 {                                         // Esc
            if FastPreview.shared.showsExternal { FastPreview.shared.close(); return }
            selected = []
            needsDisplay = true
        } else if event.keyCode == 48 && !cmd {                                 // Tab / Shift-Tab: next by name
            tabSelect(back: event.modifierFlags.contains(.shift))
        } else if !cmd && !event.modifierFlags.contains(.control), let c = event.characters, !c.isEmpty,
            c.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "_" || $0 == "-" || $0 == "." }) {
            typeSelect(c)                                                      // type-to-select
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Preview and arrow keys (alpha.102, user)

    /// The items in reading order (top row first, left to right).
    private func readingOrder() -> [Item] {
        return items.filter { slotOf[$0.key] != nil }.sorted { a, b in
            let ca = cellRect(slotOf[a.key]!), cb = cellRect(slotOf[b.key]!)
            if abs(ca.midY - cb.midY) > 2 { return ca.midY < cb.midY }      // the view is flipped: top = small y
            return ca.midX < cb.midX
        }
    }

    private func entry(_ it: Item) -> FileEntry? {
        var e: Int32 = 0
        return FileEntry.make(path: it.path, err: &e)
    }

    /// Space: PhotoLab's own preview (as in a folder). One item selected: the arrows go through the whole
    /// Desktop; several: through those.
    private func togglePreview() {
        let fp = FastPreview.shared
        if fp.showsExternal { fp.close(); return }
        let sel = selectedItems()                      // alpha.103: drives and shares too (their info card)
        guard !sel.isEmpty else { NSSound.beep(); return }
        let order = readingOrder()
        let list = sel.count > 1 ? order.filter { selected.contains($0.path) } : order
        let entries = list.compactMap { entry($0) }
        let start = entries.firstIndex { $0.path == (sel.count > 1 ? list.first?.path : sel[0].path) } ?? 0
        App.log.info("GLOBAL preview \(entries.count) item(s)")
        fp.showExternal(entries, index: start)
    }

    /// The arrows: the nearest item in that direction becomes the selection (Shift adds it); with the
    /// preview open it follows.
    private func moveSelection(_ key: UInt16, extend: Bool) {
        let fp = FastPreview.shared
        if fp.showsExternal && selected.count > 1 && !extend {
            // the preview goes through the selected items
            if let e = fp.stepExternal(key == 123 || key == 126 ? -1 : 1) { _ = e }
            return
        }
        let all = items.filter { slotOf[$0.key] != nil }
        guard !all.isEmpty else { return }
        let curPath = lastMoved.flatMap { p in selected.contains(p) ? p : nil } ?? selectedItems().last?.path
        guard let cur = all.first(where: { $0.path == curPath }) else {
            let first = readingOrder().first!
            selected = [first.path]; lastMoved = first.path; needsDisplay = true
            return
        }
        let c = cellRect(slotOf[cur.key]!)
        var best: (Item, CGFloat)? = nil
        for it in all where it.path != cur.path {
            let o = cellRect(slotOf[it.key]!)
            let dx = o.midX - c.midX, dy = o.midY - c.midY
            let ok: Bool
            switch key {
            case 123: ok = dx < -2 && abs(dy) <= abs(dx) * 1.5 + 4      // left
            case 124: ok = dx > 2 && abs(dy) <= abs(dx) * 1.5 + 4       // right
            case 126: ok = dy < -2 && abs(dx) <= abs(dy) * 1.5 + 4      // up (flipped view: up = smaller y)
            default:  ok = dy > 2 && abs(dx) <= abs(dy) * 1.5 + 4       // down
            }
            if !ok { continue }
            let main = (key == 123 || key == 124) ? abs(dx) : abs(dy)
            let cross = (key == 123 || key == 124) ? abs(dy) : abs(dx)
            let d = main + cross * 3
            if best == nil || d < best!.1 { best = (it, d) }
        }
        guard let to = best?.0 else { NSSound.beep(); return }
        var redraw: [String] = Array(selected)
        if extend { selected.insert(to.path) } else { selected = [to.path] }
        redraw.append(to.path)
        lastMoved = to.path
        for p in redraw { self.redraw(p) }
        if fp.showsExternal, let e = entry(to) {
            let order = readingOrder().compactMap { entry($0) }
            fp.showExternal(order, index: order.firstIndex { $0.path == e.path } ?? 0)
        }
    }
    private var lastMoved: String?

    // MARK: Rename in place

    /// alpha.84 (user): the box shows the whole name, on as many lines as it needs, and grows as you type.
    private func beginRename(_ it: Item) {
        guard let s = slotOf[it.key] else { return }
        endRename(commit: true)
        let f = NSTextField(frame: .zero)
        f.stringValue = it.name
        f.alignment = GlobalMode.labelPosition == "left" ? .right : (side ? .left : .center)
        f.font = font
        f.usesSingleLineMode = false
        f.cell?.wraps = true
        f.cell?.isScrollable = false
        f.lineBreakMode = .byWordWrapping
        f.delegate = self
        f.focusRingType = .none
        addSubview(f)
        editor = f
        editing = it
        editCell = cellRect(s)
        fitEditor()
        window?.makeKey()
        window?.makeFirstResponder(f)
        // the name without its extension selected, as Finder does
        let ext = Paths.fileExtension(it.name)
        let len = (it.isFolder || ext.isEmpty) ? (it.name as NSString).length : (it.name as NSString).length - (ext as NSString).length - 1
        f.currentEditor()?.selectedRange = NSRange(location: 0, length: max(0, len))
        needsDisplay = true
    }

    private var editCell = NSRect.zero

    /// The rename box: the label's width (wider for a long word), as tall as the text.
    private func fitEditor() {
        guard let f = editor, let it = editing else { return }
        let text = f.stringValue.isEmpty ? " " : f.stringValue
        let w = labelWidth + 12
        let r = (text as NSString).boundingRect(with: NSSize(width: w - 8, height: 10_000), options: [.usesLineFragmentOrigin], attributes: nameAttrs())
        let h = ceil(r.height) + 6
        let ir = iconRect(editCell)
        let x: CGFloat
        let y: CGFloat
        switch GlobalMode.labelPosition {
        case "left": x = ir.minX - 6 - w; y = editCell.midY - h / 2
        case "right": x = ir.maxX + 6; y = editCell.midY - h / 2
        default: x = editCell.midX - w / 2; y = ir.maxY + 3
        }
        _ = it
        f.frame = NSRect(x: x, y: y, width: w, height: h)
    }

    func controlTextDidChange(_ obj: Notification) { fitEditor() }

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
        if Lockdown.refuses(.rename) { return }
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

    /// alpha.102 (user: a dragged icon lagged, lost its name and looked low-resolution): each item is
    /// dragged as it looks - its icon at the screen's resolution with its name under / beside it - from a
    /// picture made at once from the ready-sized icon (no full-size icon to scale first).
    private func dragPicture(_ it: Item, _ c: NSRect) -> (NSImage, NSRect) {
        let ir = iconRect(c), tr = textRect(it, c)
        let box = ir.union(tr).insetBy(dx: -4, dy: -2)
        let (img, r) = sizedIcon(it, ir)
        let attrs = nameAttrs()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.85)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2.5
        let name = it.name
        let pic = NSImage(size: box.size, flipped: false) { _ in
            img.draw(in: r.offsetBy(dx: -box.minX, dy: -box.minY), from: .zero, operation: .sourceOver, fraction: 1)
            var a = attrs
            a[.shadow] = shadow
            (name as NSString).draw(with: tr.offsetBy(dx: -box.minX, dy: -box.minY), options: [.usesLineFragmentOrigin], attributes: a)
            return true
        }
        return (pic, box)
    }

    private func startDrag(_ event: NSEvent, shift: NSPoint = .zero) {
        let t0 = Date()
        let sel = selectedItems()
        var dragItems: [NSDraggingItem] = []
        for it in sel {
            guard let s = slotOf[it.key] else { continue }
            let di = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: it.path) as NSURL)
            if dragItems.count < 40 {
                let (pic, box) = dragPicture(it, cellRect(s))
                di.setDraggingFrame(box.offsetBy(dx: shift.x, dy: shift.y), contents: pic)
            } else {
                di.setDraggingFrame(iconRect(cellRect(s)), contents: nil)
            }
            dragItems.append(di)
        }
        guard !dragItems.isEmpty else { return }
        let session = beginDraggingSession(with: dragItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
        FileDrag.addFilenames(session.draggingPasteboard, sel.map { $0.path })
        App.log.info("GLOBAL drag of \(dragItems.count) item(s) began in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // alpha.98 (user): the Dock's Trash takes Desktop items too (unless Lockdown forbids deleting)
        return context == .withinApplication ? [.copy, .move, .generic] : Lockdown.dragMask(trash: true)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragGrab = nil
        if operation == .delete {
            // dropped on the Dock's Trash: PhotoLab moves them there (as Finder does for its own drags)
            let dragged = FileDrag.pathsOnPasteboard(session.draggingPasteboard)
            App.log.info("GLOBAL \(dragged.count) item(s) dragged from the Desktop to the Trash")
            GlobalMode.shared.trash(dragged)
            return
        }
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
        if hot != dropHighlight { let was = dropHighlight; dropHighlight = hot; redraw(was); redraw(hot) }
        if desktopSource(info) != nil && t.item == nil { return .move }        // arranging the Desktop(s)
        return FileDrag.operation(info, sources: sources, dest: t.path)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { let was = dropHighlight; dropHighlight = nil; redraw(was) }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        dropHighlight = nil
        needsDisplay = true
        let p = convert(FileDrag.location(info), from: nil)
        let sources = FileDrag.paths(info)
        let t = dropTarget(p, sources: sources)
        let L = layout
        let at = slot(at: p)
        if let src = desktopSource(info), t.item == nil {
            arrange(from: src, at: at)
            return true
        }
        let op = FileDrag.operation(info, sources: sources, dest: t.path)
        guard !op.isEmpty, !sources.isEmpty else { return false }
        if t.item == nil { for q in sources { GlobalMode.shared.wantSlot[Paths.lastComponent(q)] = (screenKey, at) } }
        GlobalMode.shared.transfer(sources, into: t.path, move: op == .move) { _ in GlobalMode.shared.reloadDesktop() }
        return true
    }

    /// Arranging (on this display, or brought over from another): the dragged items take new slots here,
    /// keeping their places relative to each other.
    fileprivate func arrange(from src: GlobalDesktopView, at: DesktopSlot) {
        let L = layout
        do {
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
        }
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

/// alpha.84 (user): the dock is optional (Settings, or the Desktop's View Options); its own items can be
/// moved (drag a tile along the dock), added (drop folders between tiles or at the end of them) and
/// removed (drag a tile off the dock). It is its own list, not a mirror of the sidebar (started from it).
/// Drives, recent folders and the Trash follow by themselves. Pointing at a tile shows its name large,
/// with the four neighbours on each side fading out in size and strength, following the pointer.
final class GlobalDockPanel: NSPanel {
    let view = GlobalDockView(frame: .zero)
    let labels = GlobalDockLabels()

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

/// The names beside the dock (never takes the mouse).
final class GlobalDockLabels: NSPanel {
    let view = GlobalDockLabelView(frame: .zero)
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = view
        alphaValue = 0
    }
    override var canBecomeKey: Bool { return false }
}

final class GlobalDockLabelView: NSView {
    /// Tile centres along the dock (in this view's coordinates) and names.
    var entries: [(center: CGFloat, name: String)] = []
    /// The pointer along the dock (same coordinates); nil = none.
    var pointer: CGFloat?
    var spacing: CGFloat = 50
    var edge = "left"
    override var isFlipped: Bool { return true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ptr = pointer else { return }
        let tm = ThemeManager.shared
        let vertical = edge != "bottom"
        // nearest first, so the clearest name is drawn on top
        let order = entries.indices.sorted { abs(entries[$0].center - ptr) > abs(entries[$1].center - ptr) }
        for i in order {
            let e = entries[i]
            let d = abs(e.center - ptr) / spacing           // 0 = pointed at; 4.5+ = gone
            if d > 4.6 { continue }
            let near = d < 0.5
            let size = max(8, 17 - 2.0 * d)
            let alpha = max(0, 1 - d / 4.6)
            let f = near ? NSFont.systemFont(ofSize: size, weight: .semibold) : NSFont.systemFont(ofSize: size, weight: .regular)
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: tm.text.withAlphaComponent(alpha)]
            let str = e.name as NSString
            var sz = str.size(withAttributes: attrs)
            sz.width = min(sz.width, vertical ? bounds.width - 24 : max(spacing * 2.2, 80))
            let pad: CGFloat = near ? 8 : 4
            var r: NSRect
            if vertical {
                let x = edge == "right" ? bounds.maxX - sz.width - pad * 2 - 4 : 4
                r = NSRect(x: x, y: e.center - sz.height / 2 - 2, width: sz.width + pad * 2, height: sz.height + 4)
            } else {
                r = NSRect(x: e.center - sz.width / 2 - pad, y: bounds.maxY - sz.height - 10, width: sz.width + pad * 2, height: sz.height + 4)
            }
            tm.sidebar.withAlphaComponent(0.88 * alpha).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
            if near {
                tm.accent.withAlphaComponent(0.8).setStroke()
                let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: r.height / 2, yRadius: r.height / 2)
                b.lineWidth = 1
                b.stroke()
            }
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            var a2 = attrs
            a2[.paragraphStyle] = para
            str.draw(with: NSRect(x: r.minX + pad, y: r.minY + 2, width: sz.width, height: sz.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a2)
        }
    }
}

final class GlobalDockView: NSView {
    struct Tile {
        let path: String         // "" = separator
        let title: String
        let kind: String         // "pinned", "volume", "recent", "trash", "sep"
    }

    weak var panel: GlobalDockPanel?
    private var tiles: [Tile] = []
    private var hover: Int?
    private var dropOn: Int?
    private var dropInsert: Int?          // a drop that adds items to the dock: before this pinned index
    private var timer: Timer?
    private var shown = true
    private var hideAt: Date?
    private var trackingArea: NSTrackingArea?
    private let tileSize: CGFloat = 46
    private let pad: CGFloat = 8
    // moving a tile
    private var downIndex: Int?
    private var downPoint = NSPoint.zero
    private var movingIndex: Int?
    private var movePoint = NSPoint.zero

    override var isFlipped: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private var vertical: Bool { return GlobalMode.dockEdge != "bottom" }
    static var trashPath: String { return Paths.join(NSHomeDirectory(), ".Trash") }
    private var pinnedCount: Int { return tiles.filter { $0.kind == "pinned" }.count }

    func reload() {
        var t: [Tile] = []
        let names = Prefs.favoriteNames
        for p in GlobalMode.dockItems {
            let title = p == NSHomeDirectory() ? "Home" : (names[p] ?? Paths.lastComponent(p))
            t.append(Tile(path: p, title: title, kind: "pinned"))
        }
        let vols = GlobalMode.volumes().filter { v in !t.contains { $0.path == v } }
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
        placeLabels()
        if let t = trackingArea { removeTrackingArea(t) }
        let ta = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    /// The names' panel: beside a side dock, above a bottom one.
    private func placeLabels() {
        guard let p = panel, let f = frames() else { return }
        let L = p.labels
        let lf: NSRect
        switch GlobalMode.dockEdge {
        case "bottom": lf = NSRect(x: f.shown.minX - 200, y: f.shown.maxY + 2, width: f.shown.width + 400, height: 44)
        case "right": lf = NSRect(x: f.shown.minX - 330, y: f.shown.minY, width: 326, height: f.shown.height)
        default: lf = NSRect(x: f.shown.maxX + 4, y: f.shown.minY, width: 326, height: f.shown.height)
        }
        L.setFrame(lf, display: false)
        L.view.edge = GlobalMode.dockEdge
        L.view.spacing = tileSize + 4
        var e: [(CGFloat, String)] = []
        for i in 0..<tiles.count where tiles[i].kind != "sep" {
            let r = rect(i)
            e.append(vertical ? (r.midY, tiles[i].title) : (r.midX + (f.shown.minX - lf.minX), tiles[i].title))
        }
        L.view.entries = e
        L.orderFront(nil)
    }

    /// The names follow the pointer (its position along the dock); nil hides them.
    private func pointNames(_ p: NSPoint?) {
        guard let L = panel?.labels, let f = frames() else { return }
        let target: CGFloat = p == nil ? 0 : 1
        if let p = p {
            L.view.pointer = vertical ? p.y : p.x + (f.shown.minX - L.frame.minX)
            L.view.needsDisplay = true
        }
        if L.alphaValue != target {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = p == nil ? 0.25 : 0.12
                L.animator().alphaValue = target
            }, completionHandler: nil)
        }
    }

    private func show(_ on: Bool) {
        guard on != shown, let p = panel, let f = frames() else { return }
        shown = on
        if !on { pointNames(nil) }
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
            if f.shown.insetBy(dx: -24, dy: -24).contains(m) || dropOn != nil || dropInsert != nil || movingIndex != nil { hideAt = nil; return }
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

    private func along(_ p: NSPoint) -> CGFloat { return vertical ? p.y : p.x }

    /// Where among the pinned tiles a point falls: the index to insert before (0...pinnedCount).
    private func insertionIndex(_ p: NSPoint) -> Int {
        let a = along(p)
        var n = 0
        for i in 0..<tiles.count where tiles[i].kind == "pinned" {
            let r = rect(i)
            let mid = vertical ? r.midY : r.midX
            if a > mid { n += 1 }
        }
        return n
    }

    private func icon(_ t: Tile) -> NSImage {
        if t.kind == "trash" {
            if let ci = CustomIcons.shared.image(.trash) { return ci }
            let full = ((try? FileManager.default.contentsOfDirectory(atPath: t.path))?.contains { !$0.hasPrefix(".") }) ?? false
            if let i = NSImage(named: full ? NSImage.trashFullName : NSImage.trashEmptyName) { return i }
        }
        return CustomIcons.shared.icon(forPath: t.path, isDirectory: true) ?? NSWorkspace.shared.icon(forFile: t.path)
    }

    override func draw(_ dirtyRect: NSRect) {
        let tm = ThemeManager.shared
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        tm.sidebar.withAlphaComponent(0.9).setFill()
        bg.fill()
        tm.separator.setStroke()
        bg.lineWidth = 1
        bg.stroke()
        // while a tile is moved, the others make room where it would go
        var moveShift: [Int: CGFloat] = [:]
        if let mi = movingIndex {
            let to = insertionIndex(movePoint)
            var pinnedIdx = 0
            let from = tiles[0..<mi].filter { $0.kind == "pinned" }.count
            for i in 0..<tiles.count where tiles[i].kind == "pinned" {
                if i != mi {
                    if pinnedIdx >= to && pinnedIdx < from { moveShift[i] = tileSize + 4 }
                    if pinnedIdx < to && pinnedIdx > from { moveShift[i] = -(tileSize + 4) }
                }
                pinnedIdx += 1
            }
        }
        for i in 0..<tiles.count {
            var r = rect(i)
            if tiles[i].kind == "sep" {
                tm.separator.setFill()
                (vertical ? NSRect(x: r.minX + 6, y: r.midY - 0.5, width: r.width - 12, height: 1)
                          : NSRect(x: r.midX - 0.5, y: r.minY + 6, width: 1, height: r.height - 12)).fill()
                continue
            }
            if i == movingIndex { continue }
            if let d = moveShift[i] { r = vertical ? r.offsetBy(dx: 0, dy: d) : r.offsetBy(dx: d, dy: 0) }
            if hover == i || dropOn == i {
                (dropOn == i ? tm.accent.withAlphaComponent(0.4) : NSColor(white: 1, alpha: 0.12)).setFill()
                NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 8, yRadius: 8).fill()
            }
            icon(tiles[i]).draw(in: r.insetBy(dx: 3, dy: 3), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        // where dropped folders would be added
        if let ins = dropInsert {
            let pinned = tiles.indices.filter { tiles[$0].kind == "pinned" }
            let pos: CGFloat
            if ins < pinned.count { let r = rect(pinned[ins]); pos = (vertical ? r.minY : r.minX) - 2 }
            else if let last = pinned.last { let r = rect(last); pos = (vertical ? r.maxY : r.maxX) + 2 }
            else { pos = pad }
            tm.accent.setFill()
            (vertical ? NSRect(x: pad, y: pos - 1.5, width: tileSize, height: 3) : NSRect(x: pos - 1.5, y: pad, width: 3, height: tileSize)).fill()
        }
        // the tile being moved, under the pointer (faded when it would be taken off the dock)
        if let mi = movingIndex {
            let off = !bounds.insetBy(dx: -40, dy: -40).contains(movePoint)
            let r = NSRect(x: movePoint.x - tileSize / 2, y: movePoint.y - tileSize / 2, width: tileSize, height: tileSize)
            icon(tiles[mi]).draw(in: r, from: .zero, operation: .sourceOver, fraction: off ? 0.35 : 0.9, respectFlipped: true, hints: nil)
        }
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = index(at: p)
        if i != hover { hover = i; needsDisplay = true }
        pointNames(p)
    }

    override func mouseEntered(with event: NSEvent) { pointNames(convert(event.locationInWindow, from: nil)) }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        needsDisplay = true
        if movingIndex == nil { pointNames(nil) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        downIndex = index(at: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if movingIndex == nil, let d = downIndex, tiles[d].kind == "pinned", hypot(p.x - downPoint.x, p.y - downPoint.y) > 5 {
            movingIndex = d
            pointNames(nil)
        }
        if movingIndex != nil {
            movePoint = p
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let mi = movingIndex {
            movingIndex = nil
            var items = GlobalMode.dockItems
            let path = tiles[mi].path
            if !bounds.insetBy(dx: -40, dy: -40).contains(p) {
                // dragged off the dock: taken off it (the folder itself is not touched)
                items.removeAll { $0 == path }
                App.log.info("GLOBAL dock: an item taken off")
            } else {
                let to = insertionIndex(p)
                if let from = items.firstIndex(of: path) {
                    items.remove(at: from)
                    items.insert(path, at: min(to > from ? to - 1 : to, items.count))
                }
            }
            GlobalMode.dockItems = items
            reload()
            return
        }
        guard let i = index(at: p), i == downIndex else { return }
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
        if t.kind == "trash" { add("Empty Trash", #selector(emptyTrash(_:))) }
        if t.kind == "volume" { add("Eject \u{201C}\(t.title)\u{201D}", #selector(ejectTile(_:))) }
        if t.kind == "pinned" { add("Remove from the Dock", #selector(removeTile(_:))) }
        if t.kind == "volume" || t.kind == "recent" { add("Keep in the Dock", #selector(keepTile(_:))) }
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
        add("Turn Off the PhotoLab Dock", #selector(turnOff(_:)))
        return m
    }

    @objc private func openTile(_ s: Any?) { if let t = menuTile { GlobalMode.open(t.path) } }
    @objc private func ejectTile(_ s: Any?) { if let t = menuTile { (NSApp.delegate as? AppDelegate)?.ejectVolume(t.path) } }
    @objc private func removeTile(_ s: Any?) {
        guard let t = menuTile else { return }
        GlobalMode.dockItems = GlobalMode.dockItems.filter { $0 != t.path }
        reload()
    }
    @objc private func keepTile(_ s: Any?) {
        guard let t = menuTile else { return }
        GlobalMode.dockItems = GlobalMode.dockItems.filter { $0 != t.path } + [t.path]
        reload()
    }
    @objc private func turnOff(_ s: Any?) { GlobalMode.dockShown = false }
    @objc private func emptyTrash(_ s: Any?) {
        // Emptying erases for good: left to Finder, after asking here.
        NSApp.activate(ignoringOtherApps: true)
        let a = ThemedAlert()
        a.messageText = "Empty the Trash?"
        a.informativeText = "Finder erases the items in the Trash for good. This can't be undone."
        _ = a.addButton(withTitle: "Empty Trash")
        _ = a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn {
            var err: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&err)
            App.log.info("GLOBAL Empty Trash asked of Finder\(err == nil ? "" : " - Finder refused")")
            needsDisplay = true
        }
    }
    @objc private func edgeChosen(_ s: NSMenuItem) { if let k = s.representedObject as? String { GlobalMode.dockEdge = k } }
    @objc private func toggleAutoHide(_ s: Any?) { GlobalMode.dockAutoHide = !GlobalMode.dockAutoHide }

    // MARK: Drops

    /// Over the middle of a tile: into it. Between pinned tiles or past the last one: added to the dock.
    private func dropOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        let p = convert(FileDrag.location(info), from: nil)
        let sources = FileDrag.paths(info)
        var into: Int? = nil
        var insert: Int? = nil
        if let k = index(at: p) {
            let r = rect(k)
            let a = along(p), lo = vertical ? r.minY : r.minX, len = vertical ? r.height : r.width
            let edgeZone = tiles[k].kind == "pinned" && (a < lo + len * 0.22 || a > lo + len * 0.78)
            if edgeZone { insert = insertionIndex(p) } else { into = k }
        } else {
            // in the gap after the pinned tiles (before the first separator)
            let pinned = tiles.indices.filter { tiles[$0].kind == "pinned" }
            if let last = pinned.last, along(p) > (vertical ? rect(last).maxY : rect(last).maxX),
                let sep = tiles.indices.first(where: { $0 > last }), along(p) < (vertical ? rect(sep).maxY : rect(sep).maxX) + 6 {
                insert = pinned.count
            } else if pinned.isEmpty { insert = 0 }
        }
        if into != dropOn || insert != dropInsert { dropOn = into; dropInsert = insert; needsDisplay = true }
        if sources.isEmpty { return [] }
        if insert != nil { return .link }
        guard let k = into else { return [] }
        if tiles[k].kind == "trash" { return sources.contains { GlobalMode.isVolume($0) } ? [] : .move }
        return FileDrag.operation(info, sources: sources, dest: tiles[k].path)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { show(true); return dropOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return dropOperation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropOn = nil; dropInsert = nil; needsDisplay = true }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let op = dropOperation(info)
        let into = dropOn, insert = dropInsert
        dropOn = nil
        dropInsert = nil
        needsDisplay = true
        let sources = FileDrag.paths(info)
        guard !op.isEmpty, !sources.isEmpty else { return false }
        if let ins = insert {
            var items = GlobalMode.dockItems.filter { !sources.contains($0) }
            items.insert(contentsOf: sources, at: min(ins, items.count))
            GlobalMode.dockItems = items
            App.log.info("GLOBAL dock: \(sources.count) item(s) added")
            reload()
            return true
        }
        guard let k = into else { return false }
        if tiles[k].kind == "trash" {
            GlobalMode.shared.trash(sources)
        } else {
            GlobalMode.shared.transfer(sources, into: tiles[k].path, move: op == .move)
        }
        return true
    }
}
