// PluginHost.swift
// Plugins (P23, alpha.53; user's design): plugins are separate small programs (.photolabplugin
// bundles) added on the Macs that need them - PhotoLab's Plugins folder, from the disk image's
// Plugins folder. PhotoLab starts a plugin and talks to it on stdin/stdout (docs/PROTOCOL.md 2);
// the plugin shows its own window. Anything that changes a file is a request to PhotoLab (host.*),
// done here through FileOperations with PhotoLab's checks: a plugin never changes files itself.
// A plugin that is missing, crashes or hangs never stops PhotoLab. Logs: PLUGIN-n, no file names.

import AppKit
import Quartz        // alpha.70: PDFKit, for host.pdf.combine

extension Notification.Name {
    static let photoLabPluginsChanged = Notification.Name("PhotoLabPluginsChanged")
    /// alpha.57: pictures whose metadata was just written outside a pane (a plugin, a face tool): panes
    /// showing them read just their details again (userInfo "files": [String]) - never the folder.
    static let photoLabFilesWritten = Notification.Name("PhotoLabFilesWritten")
}

enum FilesWritten {
    /// After a write that did not come from a pane: the panes refresh those pictures only.
    static func post(_ r: BatchReport, asked: [String]) {
        let files = Array(Set(asked + r.done.flatMap { [$0.from, $0.to] } + r.failed.map { $0.path })).filter { !$0.isEmpty }
        guard !files.isEmpty else { return }
        DispatchQueue.main.async {
            PhotoFactsStore.shared.forget(files)
            NotificationCenter.default.post(name: .photoLabFilesWritten, object: nil, userInfo: ["files": files])
        }
    }

    /// alpha.131 (user): the face tools and the Goodbye Drill always treat a picture as its whole group - a
    /// RAW's JPG / HEIC get the same change (the RAW's sidecar is written with it). Off the main thread (it
    /// lists the pictures' folders, once each).
    static func writeGroups(_ work: [(image: String, change: MetaChange)]) -> BatchReport {
        var listed: [String: [String]] = [:]
        var out: [(image: String, change: MetaChange)] = []
        var seen = Set<String>()
        for it in work {
            let all = PictureGroups.expand([it.image]) { d in
                if let n = listed[d] { return n }
                let n = (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []
                listed[d] = n
                return n
            }
            for p in all where seen.insert(p).inserted {
                let n = Paths.lastComponent(p)
                if p != it.image && (PhotoFormats.isSidecar(n) || !PhotoFormats.isImage(n)) { continue }
                out.append((image: p, change: it.change))
            }
        }
        return write(out)
    }

    /// A write outside a pane, through the one metadata queue (never at the same time as a pane's write
    /// of the same pictures), with the panes' "writing" ring on the pictures meanwhile.
    static func write(_ work: [(image: String, change: MetaChange)]) -> BatchReport {
        let images = work.map { $0.image }
        DispatchQueue.main.async { MetaPending.shared.add(images) }
        let r = BackgroundMetaWriter.shared.queue.sync { App.ops.writeMetadata(work) }
        DispatchQueue.main.async { MetaPending.shared.remove(images) }
        post(r, asked: images)
        return r
    }
}

/// One added plugin.
struct InstalledPlugin {
    let path: String
    let manifest: PluginProtocol.Manifest
    var icon: NSImage {
        if let i = manifest.icon, let img = NSImage(contentsOfFile: Paths.join(path, "Contents/Resources/" + i)) { return img }
        return PluginIcons.generic
    }
}

final class PluginStore {
    static let shared = PluginStore()

    var folder: String { return Paths.join(App.files.supportDir, "Plugins") }
    private var running: [String: PluginProcess] = [:]     // by plugin id
    private var themeObserver: NSObjectProtocol?

    /// alpha.64: running plugins follow PhotoLab's theme as it changes (Settings > Appearance).
    func watchTheme() {
        if themeObserver != nil { return }
        themeObserver = NotificationCenter.default.addObserver(forName: .findThemeChanged, object: nil, queue: .main) { [weak self] _ in
            for p in (self?.running.values).map(Array.init) ?? [] where p.isRunning { p.notifyTheme() }
        }
    }

    /// The plugins added on this Mac (sorted by name).
    func list() -> [InstalledPlugin] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        var out: [InstalledPlugin] = []
        for n in names where n.lowercased().hasSuffix("." + PluginProtocol.fileExtension) {
            let p = Paths.join(folder, n)
            if let m = PluginProtocol.readManifest(bundle: p) { out.append(InstalledPlugin(path: p, manifest: m)) }
        }
        // alpha.96 (user): in the order the user arranged them (Plugins grid, drag a tile); new ones by name after
        let order = UserDefaults.standard.stringArray(forKey: "pluginOrder") ?? []
        func rank(_ p: InstalledPlugin) -> Int { return order.firstIndex(of: p.manifest.id) ?? Int.max }
        return out.sorted {
            let a = rank($0), b = rank($1)
            if a != b { return a < b }
            return $0.manifest.name.localizedStandardCompare($1.manifest.name) == .orderedAscending
        }
    }

    /// alpha.96: the plugins' order (ids), as arranged in the Plugins grid; the Plugins menu follows it.
    func setOrder(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: "pluginOrder")
        Log.shared?.info("Plugins arranged: \(ids.count) in the new order")
    }

    // MARK: Opening

    func open(_ p: InstalledPlugin, files: [String] = []) {
        if let why = p.manifest.incompatibility {
            alert("\u{201C}\(p.manifest.name)\u{201D} can\u{2019}t be opened", "PhotoLab can\u{2019}t run this plugin: \(why). Nothing was changed.")
            return
        }
        watchTheme()
        let proc: PluginProcess
        if let r = running[p.manifest.id], r.isRunning { proc = r } else {
            proc = PluginProcess(p)
            running[p.manifest.id] = proc
        }
        proc.open(files: files) { problem in
            guard let problem = problem else { return }
            DispatchQueue.main.async {
                self.alert("\u{201C}\(p.manifest.name)\u{201D} did not open", problem + "\n\nPhotoLab itself is not affected. Nothing was changed.")
            }
        }
    }

    func quitAll() { for (_, r) in running { r.shutdown() } }

    /// alpha.165: a notice to every running plugin (main thread) - lab.shared.changed.
    func noticeAll(_ method: String, _ params: [String: Any]) {
        for p in running.values where p.isRunning { p.notice(method, params) }
    }

    /// alpha.118 (user): files a plugin opens (its manifest's "opens", e.g. InstaBinder's .instabinder) go to it -
    /// started if needed - instead of their default application. Returns the paths no installed plugin opens.
    @discardableResult
    func openWithPlugins(_ paths: [String]) -> [String] {
        let plugins = list().filter { !$0.manifest.opens.isEmpty && $0.manifest.incompatibility == nil }
        if plugins.isEmpty { return paths }
        var rest: [String] = []
        var byPlugin: [String: (InstalledPlugin, [String])] = [:]
        for p in paths {
            let ext = (p as NSString).pathExtension.lowercased()
            if let pl = plugins.first(where: { !ext.isEmpty && $0.manifest.opens.contains(ext) }) {
                var e = byPlugin[pl.manifest.id] ?? (pl, [])
                e.1.append(p)
                byPlugin[pl.manifest.id] = e
            } else {
                rest.append(p)
            }
        }
        for (_, e) in byPlugin {
            App.log.info("PLUGIN-6 \(ascii(e.0.manifest.name)) opens \(e.1.count) file(s)")
            open(e.0, files: e.1)
        }
        return rest
    }

    // MARK: Adding and removing

    @objc func addPluginFromPanel(_ sender: Any?) {
        let dmg = "/Volumes/PhotoLab/Plugins"
        let picked = FolderChooser.chooseFiles(title: "Add Plugin", prompt: "Add",
                                               message: "Choose a plugin (\u{201C}.photolabplugin\u{201D}) - the PhotoLab disk image has them in its Plugins folder.",
                                               // alpha.132: without the disk image (updated from the zip), the plugins PhotoLab carries
                                               start: FileManager.default.fileExists(atPath: dmg) ? dmg : (FileManager.default.fileExists(atPath: bundledFolder) ? bundledFolder : nil),
                                               types: [PluginProtocol.fileExtension], multiple: true)
        guard !picked.isEmpty else { return }
        add(picked)
    }

    /// alpha.67 (user: the plugins had not changed after installing a new PhotoLab - the copies PhotoLab
    /// runs are its own, in Application Support, and stayed at the version first added): PhotoLab carries
    /// the plugins built with it (Contents/Resources/Plugins) and, at launch, brings every installed plugin
    /// to that version. Plugins not added on this Mac stay not added. The old copy goes to the Trash
    /// (FileOperations' replace: the new copy is checked, then put in place). Off the main thread.
    var bundledFolder: String { return Paths.join(Bundle.main.resourcePath ?? "", "Plugins") }

    /// Installed plugins whose version is not the one this PhotoLab carries (plugins not installed: none).
    static func outdated(installed: [InstalledPlugin], bundled: [InstalledPlugin]) -> [(InstalledPlugin, InstalledPlugin)] {
        var out: [(InstalledPlugin, InstalledPlugin)] = []
        for old in installed {
            if let new = bundled.first(where: { $0.manifest.id == old.manifest.id }), new.manifest.version != old.manifest.version { out.append((old, new)) }
        }
        return out
    }

    func updateFromApp() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let s = self else { return }
            let bundled = ((try? FileManager.default.contentsOfDirectory(atPath: s.bundledFolder)) ?? [])
                .filter { $0.lowercased().hasSuffix("." + PluginProtocol.fileExtension) }
                .compactMap { n -> InstalledPlugin? in
                    let p = Paths.join(s.bundledFolder, n)
                    return PluginProtocol.readManifest(bundle: p).map { InstalledPlugin(path: p, manifest: $0) }
                }
            if bundled.isEmpty { return }
            var changed = false
            for (old, new) in PluginStore.outdated(installed: s.list(), bundled: bundled) {
                let name = Paths.lastComponent(new.path)
                if Paths.lastComponent(old.path) != name {
                    if !App.ops.trash([old.path]).failed.isEmpty { App.log.warn("W-PLUGIN-3 update: the old copy of \(ascii(old.manifest.name)) could not go to the Trash"); continue }
                }
                let r = App.ops.copy([new.path], into: s.folder, choose: { _ in .replace })
                if let f = r.failed.first {
                    App.log.error("E-PLUGIN-3 update of \(ascii(old.manifest.name)) failed: \(f.error.code)")
                    continue
                }
                App.files.clearQuarantine(Paths.join(s.folder, name))
                App.log.info("PLUGIN-3 updated: \(ascii(old.manifest.name)) \(ascii(old.manifest.version)) -> \(ascii(new.manifest.version))")
                changed = true
            }
            if changed { DispatchQueue.main.async { NotificationCenter.default.post(name: .photoLabPluginsChanged, object: nil) } }
        }
    }

    func add(_ sources: [String]) {
        _ = App.files.makeDir(folder)
        var problems: [String] = []
        var added: [String] = []
        for src in sources {
            guard src.lowercased().hasSuffix("." + PluginProtocol.fileExtension), let m = PluginProtocol.readManifest(bundle: src) else {
                problems.append("\u{201C}\(Paths.lastComponent(src))\u{201D} is not a PhotoLab plugin."); continue
            }
            if let why = m.incompatibility { problems.append("\u{201C}\(m.name)\u{201D}: \(why)."); continue }
            if let old = list().first(where: { $0.manifest.id == m.id }) {
                if Paths.parent(src) == folder { continue }
                let a = ThemedAlert()
                a.messageText = "\u{201C}\(m.name)\u{201D} is already added"
                a.informativeText = "Version \(old.manifest.version) is added on this Mac. Replace it with version \(m.version)? The old one goes to the Trash."
                a.addButton(withTitle: "Replace")
                a.addButton(withTitle: "Cancel")
                if a.runModal() != .alertFirstButtonReturn { continue }
                running[m.id]?.shutdown()
                running.removeValue(forKey: m.id)
                let t = App.ops.trash([old.path])
                if !t.failed.isEmpty { problems.append("\u{201C}\(m.name)\u{201D}: the old version could not be moved to the Trash."); continue }
            }
            let r = App.ops.copy([src], into: folder, choose: { _ in .skip })
            if let f = r.failed.first { problems.append("\u{201C}\(m.name)\u{201D}: \(f.error.description)"); continue }
            let dest = Paths.join(folder, Paths.lastComponent(src))
            // Added from the disk image on purpose: as the user's "Open Anyway" for PhotoLab itself, the
            // copy in PhotoLab's own folder may start (only there; see AppFiles.clearQuarantine).
            App.files.clearQuarantine(dest)
            added.append(m.name)
            App.log.info("PLUGIN-1 added: \(ascii(m.name)) \(ascii(m.version))")
        }
        NotificationCenter.default.post(name: .photoLabPluginsChanged, object: nil)
        if !problems.isEmpty {
            alert(added.isEmpty ? "No plugin was added" : "Some plugins were not added", problems.joined(separator: "\n"))
        }
    }

    func remove(_ p: InstalledPlugin) {
        let a = ThemedAlert()
        a.messageText = "Remove \u{201C}\(p.manifest.name)\u{201D}?"
        a.informativeText = "The plugin is moved to the Trash; this Mac no longer offers it. Its settings and the files it worked on are not touched. Add it again any time from the PhotoLab disk image."
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        running[p.manifest.id]?.shutdown()
        running.removeValue(forKey: p.manifest.id)
        let r = App.ops.trash([p.path])
        if let f = r.failed.first { alert("\u{201C}\(p.manifest.name)\u{201D} was not removed", f.error.description) }
        else { App.log.info("PLUGIN-2 removed: \(ascii(p.manifest.name))") }
        NotificationCenter.default.post(name: .photoLabPluginsChanged, object: nil)
    }

    private func alert(_ title: String, _ text: String) {
        let a = ThemedAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }
}

func ascii(_ s: String) -> String {
    return String(s.unicodeScalars.map { $0.isASCII && $0.value >= 32 ? Character($0) : "?" })
}

/// A running plugin program and the conversation with it.
/// alpha.157 (user): what plugins are doing that an update must not cut off - PhotoLab quits to install one,
/// and its plugins with it. Changes a plugin asked for that haven't been answered yet, and what a plugin says it is
/// busy with (host.busy: File Router routing a drop to Elvis, which doesn't go through PhotoLab).
enum PluginActivity {
    private static let lock = NSLock()
    private static var changes = 0
    private static var busy: [String: String] = [:]      // plugin name -> what

    static func changeStarted() { lock.lock(); changes += 1; lock.unlock() }
    static func changeEnded() { lock.lock(); changes = max(0, changes - 1); lock.unlock() }
    static func setBusy(_ name: String, _ what: String?) {
        lock.lock()
        if let w = what, !w.isEmpty { busy[name] = w } else { busy.removeValue(forKey: name) }
        lock.unlock()
    }
    /// Why an update has to wait, or nil.
    static func reason() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let (name, what) = busy.sorted(by: { $0.key < $1.key }).first { return "\(name) is \(what)." }
        if changes > 0 { return "A plugin is still changing files (copying, moving, writing or uploading)." }
        return nil
    }
}

final class PluginProcess {
    let plugin: InstalledPlugin
    private var proc: Process?
    private var input: FileHandle?
    private let reader = PluginProtocol.LineReader()
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var nextID = 1
    private var waiting: [Int: (([String: Any]?, String?) -> Void)] = [:]
    private var cancelFlags: [Int: AtomicInt] = [:]
    /// alpha.157: the ids of change requests not answered yet (PluginActivity counts them).
    private var openChanges: Set<Int> = []
    private var described = false
    private var errTail: [String] = []          // the last lines the plugin wrote to its error output
    private var errPartial = Data()
    /// alpha.113 (protocol 4): the files a plugin asked PhotoLab to watch (host.watch).
    private var watch: PluginFileWatch?

    init(_ p: InstalledPlugin) { plugin = p }

    var isRunning: Bool { return proc?.isRunning ?? false }
    private var tag: String { return ascii(plugin.manifest.name) }

    /// Starts it if needed, then asks it to show its window. `done(nil)` = fine, else the problem.
    func open(files: [String] = [], _ done: @escaping (String?) -> Void) {
        if !isRunning {
            if let p = launch() { done(p); return }
            described = false
        }
        let appearance = PluginProcess.appearanceName
        let theme = PluginProcess.themeColors
        // alpha.57 (protocol 3): what the front window shows - its folder and the selected items.
        var inputs = PluginProcess.frontSelection()
        if !files.isEmpty { inputs["open"] = files }          // alpha.118: double-clicked files it opens
        let run = { [weak self] in
            self?.request("run", ["capability": "window", "appearance": appearance, "theme": theme, "inputs": inputs], timeout: 10) { _, err in done(err) }
        }
        if described { run(); return }
        request("describe", ["protocol": PluginProtocol.version, "hostVersion": App.version, "appearance": appearance, "theme": theme], timeout: 10) { [weak self] res, err in
            if let e = err { done("It did not answer PhotoLab (\(e))."); self?.shutdown(); return }
            let proto = (res?["protocol"] as? NSNumber)?.intValue ?? 0
            if !PluginProtocol.supported.contains(proto) { done("It speaks plugin protocol \(proto), this PhotoLab \(PluginProtocol.version)."); self?.shutdown(); return }
            self?.described = true
            App.log.info("PLUGIN-3 \(self?.tag ?? "?") started (version \(ascii(res?["version"] as? String ?? "?")), protocol \(proto))")
            run()
        }
    }

    private func launch() -> String? {
        let exe = Paths.join(plugin.path, "Contents/MacOS/" + plugin.manifest.executable)
        guard FileManager.default.isExecutableFile(atPath: exe) else { return "Its program is missing or can\u{2019}t be run." }
        let p = Process()
        p.launchPath = exe
        p.arguments = []
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        // alpha.57: the plugin's error output is kept (last 20 lines) and logged, without names, if it fails.
        let errPipe = Pipe()
        p.standardError = errPipe
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let s = self else { return }
            if d.isEmpty { h.readabilityHandler = nil; return }
            s.lock.lock()
            s.errPartial.append(d)
            while let nl = s.errPartial.firstIndex(of: 0x0A) {
                let line = String(decoding: s.errPartial.subdata(in: s.errPartial.startIndex..<nl), as: UTF8.self)
                s.errPartial.removeSubrange(s.errPartial.startIndex...nl)
                if !line.isEmpty { s.errTail.append(line) }
                if s.errTail.count > 20 { s.errTail.removeFirst(s.errTail.count - 20) }
            }
            if s.errPartial.count > 4096 { s.errPartial.removeAll() }
            s.lock.unlock()
        }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let s = self else { return }
            if d.isEmpty { h.readabilityHandler = nil; return }
            for m in s.reader.feed(d) { s.handle(m) }
        }
        p.terminationHandler = { [weak self] pr in
            guard let s = self else { return }
            App.log.info("PLUGIN-4 \(s.tag) ended (status \(pr.terminationStatus))")
            s.lock.lock()
            let tail = s.errTail
            s.errTail.removeAll()
            s.lock.unlock()
            if pr.terminationStatus != 0 || pr.terminationReason == .uncaughtSignal {
                for l in tail { App.log.warn("W-PLUGIN-1 \(s.tag): " + PluginProtocol.safeLogLine(l)) }
            }
            s.lock.lock()
            let w = s.waiting
            s.waiting.removeAll()
            for (_, f) in s.cancelFlags { f.value = 1 }
            s.watch = nil
            let open = s.openChanges.count
            s.openChanges.removeAll()
            s.lock.unlock()
            for _ in 0..<open { PluginActivity.changeEnded() }
            PluginActivity.setBusy(s.tag, nil)
            PluginRooms.shared.leaveAll(s)
            for (_, f) in w { f(nil, "the plugin ended") }
        }
        do {
            if #available(macOS 10.13, *) { try p.run() } else { p.launch() }
        } catch {
            return "macOS did not start it (\(error.localizedDescription))."
        }
        proc = p
        input = inPipe.fileHandleForWriting
        return nil
    }

    func shutdown() {
        guard isRunning else { return }
        request("shutdown", [:], timeout: 2) { [weak self] _, err in
            if err != nil { self?.proc?.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.proc?.isRunning == true { self?.proc?.terminate() }
        }
    }

    // MARK: Messages

    static var appearanceName: String {
        let tm = ThemeManager.shared
        return tm.isNative ? "system" : (tm.theme.dark ? "dark" : "light")
    }

    /// alpha.64: PhotoLab's theme colours as hex (the native theme's resolved too), so plugins can draw
    /// in them (File Router's page, scroll bars).
    static var themeColors: [String: Any] {
        let tm = ThemeManager.shared
        func h(_ c: NSColor) -> String { return ThemeManager.hex(of: c) }
        var dark = tm.theme.dark
        if tm.isNative, let c = tm.background.usingColorSpace(.sRGB) {
            dark = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent < 0.5
        }
        return ["dark": dark, "background": h(tm.background), "sidebar": h(tm.sidebar),
                "alternateRow": h(tm.alternateRow), "text": h(tm.text), "secondaryText": h(tm.secondaryText), "accent": h(tm.accent),
                "selection": h(tm.selection), "separator": h(tm.separator), "warning": h(tm.warning), "error": h(tm.error),
                "fontFamily": tm.theme.fontFamily, "fontSize": tm.theme.fontSize]
    }

    /// A new file made under a free name takes `name` (replace): the earlier file of that name goes to the Trash
    /// first. Lockdown's No Delete, a volume without a Trash or a Trash that fails: the new one keeps its free name
    /// and the note says so (nothing is written over).
    private func takeTheName(_ made: String, folder: String, name: String) throws -> (String, String) {
        let target = Paths.join(folder, name)
        if made == target || !Sys.exists(target) { return (made, "") }
        if Lockdown.refuses(.delete, quiet: true) {
            // Review #16 (alpha.123): Lockdown's No Delete: the earlier file stays, the new one keeps its free name.
            return (made, "An earlier \(name) is there and Lockdown (No Delete) is on, so the new one is \(Paths.lastComponent(made)).")
        }
        guard App.ops.hasTrash(folder) else {
            return (made, "An earlier \(name) is there and this volume has no Trash, so the new one is \(Paths.lastComponent(made)).")
        }
        let t = App.ops.trash([target])
        guard t.failed.isEmpty, !Sys.exists(target) else {
            return (made, "The earlier \(name) could not be put in the Trash, so the new one is \(Paths.lastComponent(made)).")
        }
        return (try App.ops.rename(made, to: name).0, "")
    }

    /// alpha.120: a notice to the plugin (no answer expected) - room.members, room.msg (PluginRooms).
    func notice(_ method: String, _ params: [String: Any]) {
        send(["method": method, "params": params])
    }

    /// alpha.64: the theme changed - a notice (no answer expected; older plugins ignore it).
    func notifyTheme() {
        send(["method": "appearance", "params": ["appearance": PluginProcess.appearanceName, "theme": PluginProcess.themeColors]])
    }

    private func send(_ obj: [String: Any]) {
        guard let d = PluginProtocol.encode(obj), let h = input else { return }
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isRunning else { return }
        // Review #17 (alpha.124): a plain write() loop - FileHandle.write raises an exception Swift can't catch
        // when the plugin has just ended (SIGPIPE is ignored app-wide; the write then simply fails).
        let fd = h.fileDescriptor
        d.withUnsafeBytes { (p: UnsafePointer<UInt8>) -> Void in
            var off = 0
            while off < d.count {
                let n = write(fd, p + off, d.count - off)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return }
                off += n
            }
        }
    }

    private func request(_ method: String, _ params: [String: Any], timeout: Double, _ done: @escaping ([String: Any]?, String?) -> Void) {
        lock.lock()
        let id = nextID
        nextID += 1
        var finished = false
        waiting[id] = { r, e in if !finished { finished = true; done(r, e) } }
        lock.unlock()
        send(["id": id, "method": method, "params": params])
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let s = self else { return }
            s.lock.lock()
            let f = s.waiting.removeValue(forKey: id)
            s.lock.unlock()
            f?(nil, "no answer within \(Int(timeout)) s")
        }
    }

    private func handle(_ m: [String: Any]) {
        if let method = m["method"] as? String {
            let id = m["id"] as? Int
            let params = m["params"] as? [String: Any] ?? [:]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.serve(method, id: id, params: params) }
            return
        }
        guard let id = m["id"] as? Int else { return }
        lock.lock()
        let f = waiting.removeValue(forKey: id)
        lock.unlock()
        if let e = m["error"] as? [String: Any] { f?(nil, e["message"] as? String ?? "failed") } else { f?(m["result"] as? [String: Any] ?? [:], nil) }
    }

    private func reply(_ id: Int?, _ result: [String: Any]) {
        guard let id = id else { return }
        closeChange(id)
        send(["id": id, "result": result])
    }

    private func fail(_ id: Int?, _ code: String, _ message: String) {
        guard let id = id else { return }
        closeChange(id)
        send(["id": id, "error": ["code": code, "message": message]])
    }

    /// alpha.157: the requests that change files (or upload): open from the request until its answer.
    static let changeMethods: Set<String> = ["host.files.rename", "host.files.trash", "host.files.deletePermanently", "host.files.moveTo",
                                             "host.files.copy", "host.files.download", "host.files.writeNew", "host.files.makeFolders",
                                             "host.files.embedSidecars", "host.meta.write", "host.pdf.combine", "host.files.writeState"]

    private func openChange(_ id: Int) {
        lock.lock()
        let isNew = openChanges.insert(id).inserted
        lock.unlock()
        if isNew { PluginActivity.changeStarted() }
    }

    private func closeChange(_ id: Int) {
        lock.lock()
        let was = openChanges.remove(id) != nil
        lock.unlock()
        if was { PluginActivity.changeEnded() }
    }

    // MARK: Host services (what a plugin may ask PhotoLab to do)

    /// A path a plugin may have PhotoLab change: a plain full path (no "." or ".."), not PhotoLab's own
    /// folders (nor inside or above them), not Archives. Review #6, #8 (alpha.123).
    private func usable(_ p: String) -> Bool {
        return Paths.isPlain(p) && !VirtualPlaces.isVirtual(p) && !App.files.touchesOwn(p)
    }

    private func strings(_ v: Any?) -> [String]? { return v as? [String] }

    /// alpha.90: the file changes Settings > Lockdown can refuse, by method.
    static let lockdownOps: [String: LockdownOp] = [
        "host.files.rename": .rename, "host.files.trash": .delete, "host.files.deletePermanently": .delete,
        "host.files.moveTo": .move, "host.files.copy": .copy, "host.files.download": .copy,
    ]

    /// alpha.167 (user): what the user confirmed for this plugin's Elvis changes (ElvisPluginHost).
    let elvisGrants = ElvisPluginGrants()

    private func serve(_ method: String, id: Int?, params: [String: Any]) {
        if let i = id, PluginProcess.changeMethods.contains(method) || ElvisPluginHost.changeMethods.contains(method) { openChange(i) }
        if let op = PluginProcess.lockdownOps[method], Lockdown.refuses(op, quiet: true) {
            fail(id, PluginProtocol.Code.refused, LockdownRules.refusal(op).text); return
        }
        switch method {
        case "host.log":
            let t = ascii(params["text"] as? String ?? "")
            if (params["level"] as? String) == "warn" { App.log.warn("PLUGIN \(tag): \(t)") } else { App.log.info("PLUGIN \(tag): \(t)") }

        case "host.elvis.chooseFolder":
            // alpha.160 (user): a PhotoLab window to choose an Elvis folder (PhotoLab's own login first if needed)
            let start = params["start"] as? String ?? "/"
            let title = ascii(params["title"] as? String ?? "Choose an Elvis Folder")
            let message = params["message"] as? String ?? "Choose the Elvis folder, then click Confirm."
            DispatchQueue.main.async { [weak self] in
                ElvisFolderChooser.choose(title: title, message: message, start: start) { path in
                    if let p = path { self?.reply(id, ["path": p]) } else { self?.reply(id, ["cancelled": true]) }
                }
            }

        case let m where m.hasPrefix("host.elvis."):
            // alpha.167 (user): every other Elvis request - PhotoLab's login, session and safeties (ElvisPluginHost)
            let flag = AtomicInt()
            if let i = id { lock.lock(); cancelFlags[i] = flag; lock.unlock() }
            ElvisPluginHost.serve(m, params, plugin: tag, grants: elvisGrants, cancelled: { flag.value != 0 },
                                  progress: { [weak self] p in
                                      var q = p
                                      q["call"] = id ?? 0
                                      self?.send(["event": "progress", "params": q])
                                  }, done: { [weak self] r, err in
                                      if let i = id { self?.lock.lock(); self?.cancelFlags.removeValue(forKey: i); self?.lock.unlock() }
                                      if let e = err { self?.fail(id, PluginProtocol.Code.failed, e) } else { self?.reply(id, r ?? [:]) }
                                  })

        case "host.busy":
            // alpha.157: {what: "routing a drop to Elvis"} while busy, {} when done (cleared when the plugin ends)
            let w = ascii(params["what"] as? String ?? "")
            PluginActivity.setBusy(tag, w.isEmpty ? nil : w)

        case "host.cancel":
            if let c = params["call"] as? Int { lock.lock(); cancelFlags[c]?.value = 1; lock.unlock() }

        case "host.foldersChanged":
            let folders = strings(params["folders"]) ?? []
            DispatchQueue.main.async { NotificationCenter.default.post(name: .findFoldersChanged, object: nil, userInfo: ["folders": folders]) }

        case "host.reveal":
            guard let p = params["path"] as? String, p.hasPrefix("/") else { fail(id, PluginProtocol.Code.badParams, "path"); return }
            // alpha.60: open: true shows the folder's own contents (instead of the Finder).
            let openIt = (params["open"] as? NSNumber)?.boolValue ?? false
            DispatchQueue.main.async { PhotoLabReveal.show(p, open: openIt) }
            reply(id, ["ok": true])

        case "host.exif.read":
            guard let files = strings(params["files"]), let args = strings(params["args"]), files.allSatisfyCompat({ $0.hasPrefix("/") }),
                PluginProtocol.exifArgsAllowed(args) else {
                fail(id, PluginProtocol.Code.refused, "only reading ExifTool arguments, with absolute paths"); return
            }
            var records: [Any] = []
            var i = 0
            while i < files.count {
                let chunk = Array(files[i..<min(files.count, i + 40)])
                i += 40
                if let d = ExifTool.runBatch(["-json"] + args.filter { $0 != "-json" && $0 != "-j" }, files: chunk, timeout: 60 + Double(chunk.count) * 3),
                    let arr = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [Any] {
                    records += arr
                }
            }
            reply(id, ["records": records])

        case "host.files.rename":
            guard let p = params["path"] as? String, let name = params["name"] as? String, usable(p) else {
                fail(id, PluginProtocol.Code.refused, "not a path a plugin may rename"); return
            }
            do {
                let (np, _) = try App.ops.rename(p, to: name)
                reply(id, ["path": np])
            } catch {
                fail(id, PluginProtocol.Code.failed, (error as? FileOpError)?.description ?? "\(error)")
            }

        case "host.meta.write":
            guard let items = params["items"] as? [[String: Any]] else { fail(id, PluginProtocol.Code.badParams, "items"); return }
            var work: [(image: String, change: MetaChange)] = []
            for it in items {
                guard let p = it["path"] as? String, usable(p), it["set"] == nil || it["set"] is [String: String] else {
                    fail(id, PluginProtocol.Code.refused, "an item is not a picture a plugin may write"); return
                }
                let set = it["set"] as? [String: String] ?? [:]
                var ch = MetaChange()
                // alpha.132 (protocol 5, Approved): a star rating 0-5 (0 removes it) with the fields.
                if let r = (it["rating"] as? NSNumber)?.intValue {
                    guard (0...5).contains(r) else { fail(id, PluginProtocol.Code.badParams, "rating"); return }
                    ch.rating = r
                }
                for (k, v) in set {
                    guard let f = MetaField(rawValue: k) else { fail(id, PluginProtocol.Code.badParams, "unknown field " + k); return }
                    ch.set[f] = v
                }
                if !ch.isEmpty { work.append((image: p, change: ch)) }
            }
            // alpha.57: through the one metadata queue (never alongside a pane's write); panes then read
            // just these pictures again.
            let r = FilesWritten.write(work)
            reply(id, report(r))

        case "host.files.trash":
            guard let paths = strings(params["paths"]), paths.allSatisfyCompat({ usable($0) }) else {
                fail(id, PluginProtocol.Code.refused, "not paths a plugin may remove"); return
            }
            let r = App.ops.trash(paths)
            var failed: [[String: Any]] = []
            for f in r.failed {
                var noTrash = false
                if case .trashUnavailable = f.error { noTrash = true }
                failed.append(["path": f.path, "why": f.error.description, "noTrash": noTrash])
            }
            reply(id, ["done": r.done.map { $0.from }, "failed": failed])

        case "host.files.deletePermanently":
            // PhotoLab S1: only where there is no Trash, and only after PhotoLab itself asked the user.
            guard let paths = strings(params["paths"]), !paths.isEmpty, paths.allSatisfyCompat({ usable($0) }) else {
                fail(id, PluginProtocol.Code.refused, "not paths a plugin may remove"); return
            }
            if paths.contains(where: { App.ops.hasTrash($0) }) {
                fail(id, PluginProtocol.Code.refused, "these can go to the Trash (host.files.trash)"); return
            }
            let reason = params["reason"] as? String ?? ""
            var yes = false
            DispatchQueue.main.sync {
                let a = ThemedAlert()
                a.messageText = "\u{201C}\(plugin.manifest.name)\u{201D} asks to delete \(paths.count) file(s) permanently"
                var names = paths.prefix(8).map { Paths.lastComponent($0) }.joined(separator: "\n")
                if paths.count > 8 { names += "\n\u{2026} and \(paths.count - 8) more" }
                a.informativeText = (reason.isEmpty ? "" : reason + "\n\n") + "They are on a volume without a Trash, so this can\u{2019}t be undone.\n\n" + names
                a.addButton(withTitle: "Delete Permanently")
                a.addButton(withTitle: "Keep Them")
                yes = a.runModal() == .alertFirstButtonReturn
            }
            if !yes { reply(id, ["declined": true, "done": [String](), "failed": [[String: Any]]()]); return }
            let r = App.ops.deleteImmediately(paths)
            reply(id, ["declined": false, "done": r.done.map { $0.from }, "failed": r.failed.map { ["path": $0.path, "why": $0.error.description] }])

        case "host.files.embedSidecars":
            guard let pairs = params["pairs"] as? [[String: String]] else { fail(id, PluginProtocol.Code.badParams, "pairs"); return }
            var list: [(image: String, sidecar: String)] = []
            for p in pairs {
                guard let img = p["image"], let sc = p["sidecar"], usable(img), sc.hasPrefix("/") else {
                    fail(id, PluginProtocol.Code.refused, "not a picture a plugin may write"); return
                }
                list.append((image: img, sidecar: sc))
            }
            let flag = AtomicInt()
            if let id = id { lock.lock(); cancelFlags[id] = flag; lock.unlock() }
            ExifToolPool.shared.hold("plugin")
            let images = list.map { $0.image }
            DispatchQueue.main.async { MetaPending.shared.add(images) }
            let r = BackgroundMetaWriter.shared.queue.sync {
                App.ops.embedSidecars(list, isCancelled: { flag.value != 0 }, progress: { [weak self] n, t in
                    guard let id = id else { return }
                    self?.send(["event": "progress", "params": ["call": id, "done": n, "total": t]])
                })
            }
            ExifToolPool.shared.release("plugin")
            DispatchQueue.main.async {
                MetaPending.shared.remove(images)
                PhotoFactsStore.shared.forget(images)
                NotificationCenter.default.post(name: .photoLabFilesWritten, object: nil, userInfo: ["files": images])
            }
            if let id = id { lock.lock(); cancelFlags.removeValue(forKey: id); lock.unlock() }
            reply(id, ["embedded": r.embedded, "failed": r.failed.map { ["path": $0.path, "why": $0.why] }, "notes": r.notes, "cancelled": r.cancelled])

        // MARK: alpha.57 (protocol 3): what PhotoLab hands a plugin, from what it already holds.

        case "host.pdf.combine":
            // alpha.70 (BinderDrop: the combined PDF is the pages' own PDFs put together, no InDesign export).
            // {sources: [pdf], folder, name} -> {path, pages}: a new file (never over another: "name 2" if
            // taken), read back and its page count checked before it is reported.
            let sources = (params["sources"] as? [Any] ?? []).compactMap { $0 as? String }
            let folder = params["folder"] as? String ?? "", name = params["name"] as? String ?? ""
            if sources.isEmpty || folder.isEmpty || name.isEmpty { fail(id, PluginProtocol.Code.badParams, "sources, folder and name are needed"); return }
            // Review #8 (alpha.123): the same places as every other file a plugin has PhotoLab write.
            guard usable(folder), FileOperations.nameProblem(name) == nil else { fail(id, PluginProtocol.Code.refused, "not a file a plugin may save"); return }
            let out = PDFDocument()
            var expected = 0
            for (i, src) in sources.enumerated() {
                guard let d = PDFDocument(url: URL(fileURLWithPath: src)) else {
                    fail(id, PluginProtocol.Code.failed, "PDF \(i + 1) of \(sources.count) could not be read; nothing was made")
                    return
                }
                for p in 0..<d.pageCount {
                    if let page = d.page(at: p)?.copy() as? PDFPage { out.insert(page, at: out.pageCount); expected += 1 }
                }
            }
            guard expected > 0, let data = out.dataRepresentation() else { fail(id, PluginProtocol.Code.failed, "the combined PDF could not be made; nothing was written"); return }
            do {
                let (made, _) = try App.ops.writeNewFile(data, in: folder, name: name)
                guard let back = PDFDocument(url: URL(fileURLWithPath: made)), back.pageCount == expected else {
                    fail(id, PluginProtocol.Code.failed, "the combined PDF did not read back with \(expected) pages")
                    return
                }
                // alpha.166 (InstaBinder's live combined PDF): replace - the earlier file of that name to the Trash,
                // once the new one is checked and in place
                let (path, note) = (params["replace"] as? NSNumber)?.boolValue == true ? try takeTheName(made, folder: folder, name: name) : (made, "")
                App.log.info("PLUGIN-PDF combined \(sources.count) PDF(s), \(expected) page(s)")
                reply(id, ["path": path, "pages": expected, "note": note])
            } catch {
                fail(id, PluginProtocol.Code.failed, (error as? FileOpError)?.description ?? "\(error)")
            }

        case "host.chooseFolder", "host.choose":
            // alpha.60: PhotoLab's own chooser (FolderChooser), never the system's open/save panels (the user).
            // host.chooseFolder {title, prompt, message, start} -> {path} | {cancelled}
            // host.choose {title, prompt, message, start, folders, files, types, multiple, saveName} -> {paths} ([] = cancelled)
            // Only answers where to read or save: nothing is changed here (a plugin's own files still go through host.files.*).
            var o = FolderChooser.Options()
            o.title = "\(plugin.manifest.name): " + ((params["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (method == "host.choose" ? "Choose" : "Choose a Folder"))
            o.prompt = (params["prompt"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Choose"
            o.message = params["message"] as? String ?? ""
            o.start = params["start"] as? String
            if method == "host.choose" {
                o.files = (params["files"] as? NSNumber)?.boolValue ?? false
                o.folders = (params["folders"] as? NSNumber)?.boolValue ?? !o.files
                o.types = (params["types"] as? [Any] ?? []).compactMap { $0 as? String }
                o.multiple = (params["multiple"] as? NSNumber)?.boolValue ?? false
                o.saveName = params["saveName"] as? String
            }
            let chosen = FolderChooser.runFromBackground(o)      // not main.sync: the chooser's listings need the main queue free
            if method == "host.choose" { reply(id, ["paths": chosen]) }
            else if let c = chosen.first { reply(id, ["path": c]) } else { reply(id, ["cancelled": true]) }

        case "host.selection":
            var sel: [String: Any] = [:]
            DispatchQueue.main.sync { sel = PluginProcess.frontSelection() }
            reply(id, sel)

        case "host.picture":
            // A picture from PhotoLab's thumbnail / preview cache, else its embedded preview (the shared
            // reader): never the RAW decoded, never a second read when PhotoLab has it already.
            guard let p = params["path"] as? String, p.hasPrefix("/"), !VirtualPlaces.isVirtual(p) else {
                fail(id, PluginProtocol.Code.badParams, "path"); return
            }
            let px = min(2048, max(64, (params["maxPixels"] as? NSNumber)?.intValue ?? 1024))
            // alpha.115 (InstaBinder's Space preview): preview: true asks for the best picture that is cheap -
            // PhotoLab's saved screen-size preview (made when it last showed the file), else a full read only
            // when the file is on a local disk or small (80 MB); never a big Photoshop file pulled over a share.
            var big: CGImage? = nil
            if (params["preview"] as? NSNumber)?.boolValue == true, px > 1024 {
                var e: Int32 = 0
                let st = Sys.statInfo(p, &e)
                let cheap = st.map { $0.size <= 80_000_000 || !VolumeRegistry.shared.treatAsNetwork(p) } ?? false
                big = ImageMeta.preview(path: p, maxPixels: px, allowSlow: cheap, size: st?.size, modified: st?.modified)?.image
                if let b = big, max(b.width, b.height) < 600 { big = nil }       // only a thumbnail: the usual way below
            }
            guard let cg0 = big ?? ImageMeta.thumbnail(path: p, maxPixels: px) else {
                fail(id, PluginProtocol.Code.failed, "no picture"); return
            }
            // alpha.128: checked against the file's own size and orientation - a preview that lost its rotation is
            // turned the way the file says (InstaBinder laid such verticals out as horizontals)
            let fixed = ImageMeta.matchingOrientation(cg0, path: p)
            if fixed.turned { App.log.info("PLUGIN-7 a preview stood the other way from its file; turned as the file's orientation says") }
            let cg = fixed.image
            guard let jpg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
                fail(id, PluginProtocol.Code.failed, "no picture"); return
            }
            reply(id, ["jpeg": jpg.base64EncodedString(), "width": cg.width, "height": cg.height])

        case "host.meta.read":
            // PhotoLab's own reader (only the metadata blocks; no ExifTool where it can do without).
            guard let files = strings(params["files"]), files.count <= 5000, files.allSatisfyCompat({ $0.hasPrefix("/") && !VirtualPlaces.isVirtual($0) }) else {
                fail(id, PluginProtocol.Code.badParams, "files (absolute, at most 5000)"); return
            }
            let vals = App.ops.readMetadataValues(files)
            var out: [String: Any] = [:]
            for f in files {
                guard let rec = vals[f] else { continue }
                var d: [String: Any] = ["rating": MetaPlan.currentRating(in: rec), "colorClass": MetaPlan.currentColorClass(in: rec)]
                for m in MetaField.all {
                    let v = MetaPlan.current(m, in: rec)
                    if !v.isEmpty { d[m.rawValue] = v }
                }
                out[f] = d
            }
            reply(id, ["records": out])

        case "host.sharedText.append":
            guard let p = params["path"] as? String, let text = params["text"] as? String else { fail(id, PluginProtocol.Code.badParams, "path, text"); return }
            if App.files.appendSharedToolText(text, to: p) { reply(id, ["ok": true]) } else { fail(id, PluginProtocol.Code.refused, "not a shared file PhotoLab writes") }

        case "host.sharedText.write":
            guard let p = params["path"] as? String, let text = params["text"] as? String else { fail(id, PluginProtocol.Code.badParams, "path, text"); return }
            if App.files.writeSharedToolText(text, to: p) { reply(id, ["ok": true]) } else { fail(id, PluginProtocol.Code.refused, "not a shared file PhotoLab writes, or it could not be saved") }

        case "host.files.makeFolders":
            // alpha.55 (File Router shortcut zones): folders made where missing; existing ones used as they are.
            guard let paths = strings(params["paths"]), paths.allSatisfyCompat({ usable($0) }) else {
                fail(id, PluginProtocol.Code.refused, "not folders a plugin may make"); return
            }
            for p in paths {
                do { try App.ops.ensureFolders(p) } catch {
                    fail(id, PluginProtocol.Code.failed, (error as? FileOpError)?.description ?? "\(error)"); return
                }
            }
            reply(id, ["ok": true])

        case "host.files.writeNew":
            // alpha.59 (Turnover QC's paperwork PDF): new content saved as a new file - temporary name,
            // read back, then put in place (FileOperations.writeNewFile, never overwrites). replace: an
            // older file of that name goes to the Trash once the new one is in place; where there is no
            // Trash the new one keeps a free name ("name 2.pdf") and the answer says so.
            guard let folder = params["folder"] as? String, let name = params["name"] as? String, usable(folder),
                let b64 = params["data"] as? String, let data = Data(base64Encoded: b64), FileOperations.nameProblem(name) == nil else {
                fail(id, PluginProtocol.Code.refused, "not a file a plugin may save"); return
            }
            do {
                try App.ops.ensureFolders(folder)
                let (made, _) = try App.ops.writeNewFile(data, in: folder, name: name)
                let (path, note) = (params["replace"] as? NSNumber)?.boolValue == true ? try takeTheName(made, folder: folder, name: name) : (made, "")
                reply(id, ["path": path, "note": note])
            } catch {
                fail(id, PluginProtocol.Code.failed, (error as? FileOpError)?.description ?? "\(error)")
            }

        case "host.files.moveTo":
            // alpha.56 (BinderDrop): an earlier version moved aside ("z_Previous Versions"), or back where it was:
            // into `folder` (made if missing) as `name`, a free name ("name 2") if taken. Never overwrites.
            guard let p = params["path"] as? String, let folder = params["folder"] as? String, let name = params["name"] as? String,
                usable(p), usable(folder), !name.isEmpty, !name.contains("/"), FileOperations.nameProblem(name) == nil else {
                fail(id, PluginProtocol.Code.refused, "not a move a plugin may ask for"); return
            }
            do {
                try App.ops.ensureFolders(folder)
                let r = App.ops.move([p], into: folder, choose: { _ in .keepBoth })
                guard let moved = r.done.first?.to else {
                    fail(id, PluginProtocol.Code.failed, r.failed.first?.error.description ?? "it was not moved"); return
                }
                var final = moved
                if Paths.lastComponent(final) != name {
                    let target = FileOperations.uniqueName(for: name, in: folder)
                    if target != Paths.lastComponent(final) { final = try App.ops.rename(final, to: target).0 }
                }
                reply(id, ["path": final])
            } catch {
                fail(id, PluginProtocol.Code.failed, (error as? FileOpError)?.description ?? "\(error)")
            }

        case "host.files.copy":
            // alpha.55 (File Router shortcut zones): PhotoLab's checked copy (temporary name, verified, then
            // put in place; never overwrites). conflict: keepBoth / skip / replace (the existing item goes to
            // the Trash; where there is none PhotoLab asks before replacing a FILE permanently).
            guard let sources = strings(params["sources"]), !sources.isEmpty, let into = params["into"] as? String,
                usable(into), sources.allSatisfyCompat({ $0.hasPrefix("/") && !VirtualPlaces.isVirtual($0) }) else {
                fail(id, PluginProtocol.Code.refused, "not a copy a plugin may ask for"); return
            }
            let conflict = params["conflict"] as? String ?? "keepBoth"
            let choice: ConflictChoice = conflict == "replace" ? .replace : conflict == "skip" ? .skip : .keepBoth
            var permanent = false
            if choice == .replace, !App.ops.hasTrash(into) {
                let clash = FileOperations.conflicts(sources, into: into)
                if !clash.isEmpty {
                    DispatchQueue.main.sync {
                        let a = ThemedAlert()
                        a.messageText = "\u{201C}\(plugin.manifest.name)\u{201D} asks to replace \(clash.count) file(s) permanently"
                        var names = clash.prefix(8).map { Paths.lastComponent($0) }.joined(separator: "\n")
                        if clash.count > 8 { names += "\n\u{2026} and \(clash.count - 8) more" }
                        a.informativeText = "The folder is on a volume without a Trash, so the files being replaced can\u{2019}t be put back. Each one is deleted only after its new copy is in place and checked.\n\n" + names
                        a.addButton(withTitle: "Replace Permanently")
                        a.addButton(withTitle: "Keep Them")
                        permanent = a.runModal() == .alertFirstButtonReturn
                    }
                }
            }
            let flag = AtomicInt()
            if let id = id { lock.lock(); cancelFlags[id] = flag; lock.unlock() }
            let tp = TransferProgress()
            tp.plan(sources)
            tp.stopCheck = { flag.value != 0 }
            let ticking = AtomicInt()
            ticking.value = 1
            if let id = id {
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    while ticking.value != 0 {
                        usleep(400_000)
                        if ticking.value == 0 { break }
                        let st = tp.state()
                        var e: Int32 = 0
                        var now: Int64 = 0
                        if let c = st.innerCopy { now = st.innerBytesDone + (Sys.lstatInfo(c, &e)?.size ?? 0) }
                        else if let p = st.partial, let i = Sys.lstatInfo(p, &e), !i.isDirectory { now = i.size }
                        self?.send(["event": "progress", "params": ["call": id, "bytes": st.bytesDone + now, "total": st.bytesTotal,
                                                                     "files": st.filesDone + st.innerFilesDone, "filesTotal": st.filesTotal]])
                    }
                }
            }
            let r = App.ops.copy(sources, into: into, choose: { _ in choice }, isCancelled: { flag.value != 0 },
                                 progress: tp, replaceWithoutTrash: permanent)
            ticking.value = 0
            if let id = id { lock.lock(); cancelFlags.removeValue(forKey: id); lock.unlock() }
            reply(id, ["done": r.done.map { ["from": $0.from, "to": $0.to] }, "skipped": r.skipped,
                       "failed": r.failed.map { ["path": $0.path, "why": $0.error.description] },
                       "notes": r.notes, "cancelled": r.cancelled])

        // MARK: alpha.132 (protocol 5, Approved): finding files, Archives, downloads

        case "host.files.find":
            // Files whose name contains `contains` (any case), of the given types, under `roots`: PhotoLab's own fast
            // listing (getattrlistbulk: one request per folder, also on shares), folder by folder, off the main thread.
            // Never followed: links, packages (.app ...), hidden items, the folders in `skip`, folders named in
            // `skipNames` (e.g. Caches), every user's own Library folder and Archives. Progress {call, scanned, found}.
            guard let roots = strings(params["roots"]), !roots.isEmpty, roots.allSatisfyCompat({ $0.hasPrefix("/") }),
                let needle0 = params["contains"] as? String, needle0.trimmingCharacters(in: .whitespaces).count >= 2 else {
                fail(id, PluginProtocol.Code.badParams, "roots, contains"); return
            }
            let needle = needle0.precomposedStringWithCanonicalMapping.lowercased()
            let types = Set((strings(params["types"]) ?? []).map { $0.lowercased() })
            let skip = (strings(params["skip"]) ?? []).map { Paths.normalize($0, home: NSHomeDirectory()) }
            let skipNames = Set((strings(params["skipNames"]) ?? []).map { $0.lowercased() })
            let skipSuffixes = [".app", ".photoslibrary", ".framework", ".xcodeproj", ".bundle", ".photolabplugin"]
            let limit = min(max((params["limit"] as? NSNumber)?.intValue ?? 5000, 1), 20000)
            let flag = AtomicInt()
            if let id = id { lock.lock(); cancelFlags[id] = flag; lock.unlock() }
            var items: [[String: Any]] = []
            var problems: [String] = []
            var scanned = 0
            var lastTick = Date()
            var seen = Set<String>()
            func skipped(_ p: String) -> Bool {
                if VirtualPlaces.isVirtual(p) { return true }
                for s in skip where p == s || p.hasPrefix(s + "/") { return true }
                let parts = p.split(separator: "/")
                if parts.count == 3 && parts[0] == "Users" && parts[2] == "Library" { return true }
                return false
            }
            for root in roots where flag.value == 0 {
                var e: Int32 = 0
                guard let ri = Sys.statInfo(root, &e), ri.isDirectory else { problems.append(root); continue }
                var stack = [root]
                while let dir = stack.popLast(), flag.value == 0, items.count < limit {
                    let r = DirectoryReader.read(dir, includeHidden: false, isCancelled: { flag.value != 0 })
                    for en in r.entries {
                        scanned += 1
                        let low = en.name.lowercased()
                        if en.kind == .directory {
                            if skipNames.contains(low) || skipSuffixes.contains(where: { low.hasSuffix($0) }) { continue }
                            if !skipped(en.path) { stack.append(en.path) }
                            continue
                        }
                        guard en.kind == .file, !en.name.hasPrefix("._") else { continue }
                        if !types.isEmpty && !types.contains(Paths.fileExtension(en.name).lowercased()) { continue }
                        guard en.name.precomposedStringWithCanonicalMapping.lowercased().contains(needle) else { continue }
                        guard seen.insert("\(en.device):\(en.inode)").inserted else { continue }
                        items.append(["path": en.path, "size": en.size, "mtime": en.modified, "btime": en.created,
                                      "dev": NSNumber(value: en.device), "ino": NSNumber(value: en.inode)])
                    }
                    if Date().timeIntervalSince(lastTick) > 0.5, let id = id {
                        lastTick = Date()
                        send(["event": "progress", "params": ["call": id, "scanned": scanned, "found": items.count]])
                    }
                }
            }
            if let id = id { lock.lock(); cancelFlags.removeValue(forKey: id); lock.unlock() }
            reply(id, ["items": items, "scanned": scanned, "unavailable": problems, "cancelled": flag.value != 0, "limited": items.count >= limit])

        case "host.archives.find":
            // The Find Anything indexes this Mac has (Archives): names containing `text`, of the given types. Each
            // match with its real path when its drive is connected here ("" when not). Read-only, instant.
            guard let text = params["text"] as? String, text.trimmingCharacters(in: .whitespaces).count >= 3 else {
                fail(id, PluginProtocol.Code.badParams, "text"); return
            }
            let types = (strings(params["types"]) ?? []).map { $0.lowercased() }.filter { !$0.isEmpty && !$0.contains(" ") }
            let needle = text.precomposedStringWithCanonicalMapping.lowercased()
            let q = "\"" + text.replacingOccurrences(of: "\"", with: "") + "\"" + (types.isEmpty ? "" : " type:" + types.joined(separator: ","))
            let cat = ArchiveCatalog.shared
            let res = cat.searchRows(q, scope: ArchiveCatalog.root, content: false, localOnly: true, limit: 2000)
            var items: [[String: Any]] = []
            for (ix, row) in res.rows where !row.isFolder {
                guard row.name.precomposedStringWithCanonicalMapping.lowercased().contains(needle) else { continue }
                if !types.isEmpty && !types.contains(row.ext.lowercased()) && !types.contains(Paths.fileExtension(row.name).lowercased()) { continue }
                let real = cat.connectedRealPath(cat.virtualPath(ix, row.relPath)) ?? ""
                items.append(["path": real, "index": ix.name, "name": row.name, "size": row.size, "mtime": row.mtime, "connected": !real.isEmpty])
            }
            reply(id, ["items": items, "status": ascii(res.status), "indexes": cat.visible().count])

        case "host.files.download":
            // A file from a web address (Elvis' original), saved by PhotoLab: the download lands in the system's
            // temporary folder, is size-checked, then put into `folder` with PhotoLab's checked copy under a free
            // version of `name` (never over another file). Headers: the plugin's own session (cookie). Progress
            // {call, bytes, total}; host.cancel stops it.
            guard let us = params["url"] as? String, let url = URL(string: us), let sc = url.scheme?.lowercased(), sc == "http" || sc == "https",
                let folder = params["folder"] as? String, let name = params["name"] as? String, usable(folder),
                !name.isEmpty, !name.contains("/"), FileOperations.nameProblem(name) == nil else {
                fail(id, PluginProtocol.Code.refused, "not a download a plugin may ask for"); return
            }
            // alpha.167 (user): nothing from Elvis this way - a plugin asks host.elvis.download (PhotoLab's session, tape check)
            if let h = url.host?.lowercased(), let es = URL(string: Elvis.server)?.host?.lowercased(), h == es {
                fail(id, PluginProtocol.Code.refused, "Elvis originals are downloaded with host.elvis.download"); return
            }
            let want = (params["size"] as? NSNumber)?.int64Value ?? -1
            var req = URLRequest(url: url)
            req.timeoutInterval = 120
            for (k, v) in params["headers"] as? [String: String] ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            let session = URLSession(configuration: cfg)
            let flag = AtomicInt()
            if let id = id { lock.lock(); cancelFlags[id] = flag; lock.unlock() }
            let sem = DispatchSemaphore(value: 0)
            var outPath: String? = nil, outError = "the download did not finish"
            let task = session.downloadTask(with: req) { tmp, resp, err in
                defer { sem.signal() }
                if let err = err { outError = "the server could not be reached (\(err.localizedDescription))"; return }
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let t = tmp else { outError = "the server answered HTTP \(status)"; return }
                var e: Int32 = 0
                let got = Sys.lstatInfo(t.path, &e)?.size ?? -1
                if want >= 0 && got != want { outError = "\(got) bytes arrived, \(want) expected"; return }
                do {
                    try App.ops.ensureFolders(folder)
                    let r = App.ops.copy([t.path], into: folder, choose: { _ in .keepBoth })
                    guard let copied = r.done.first?.to else { outError = r.failed.first?.error.description ?? "it could not be saved"; return }
                    let target = FileOperations.uniqueName(for: name, in: folder)
                    if target == Paths.lastComponent(copied) { outPath = copied } else { outPath = try App.ops.rename(copied, to: target).0 }
                } catch {
                    outError = (error as? FileOpError)?.description ?? "\(error)"
                }
            }
            task.resume()
            while sem.wait(timeout: .now() + 0.5) == .timedOut {
                if flag.value != 0 { task.cancel() }
                if let id = id {
                    send(["event": "progress", "params": ["call": id, "bytes": task.countOfBytesReceived,
                                                          "total": max(task.countOfBytesExpectedToReceive, want)]])
                }
            }
            session.finishTasksAndInvalidate()
            if let id = id { lock.lock(); cancelFlags.removeValue(forKey: id); lock.unlock() }
            if let p = outPath { reply(id, ["path": p]) } else { fail(id, PluginProtocol.Code.failed, flag.value != 0 ? "cancelled" : outError) }

        // MARK: alpha.110 (protocol 4, InstaBinder)

        case "host.files.writeState":
            // A plugin's own working file (PluginProtocol.workingFileExtensions only). {folder, name, data}: the
            // first save, a new file under a free name (never over another file). {path, data}: that file
            // replaced as a whole, read back before it takes the old one's place, no Trash copy per save.
            guard let b64 = params["data"] as? String, let data = Data(base64Encoded: b64) else {
                fail(id, PluginProtocol.Code.badParams, "data"); return
            }
            func allowedName(_ n: String) -> Bool {
                let ext = (n as NSString).pathExtension.lowercased()
                return !ext.isEmpty && PluginProtocol.workingFileExtensions.contains(ext) && FileOperations.nameProblem(n) == nil
            }
            do {
                if let p = params["path"] as? String {
                    guard usable(p), allowedName(Paths.lastComponent(p)) else { fail(id, PluginProtocol.Code.refused, "not a working file a plugin may save"); return }
                    let path = try App.ops.writeWorkingFile(data, replacing: p, allowedExtensions: PluginProtocol.workingFileExtensions)
                    reply(id, ["path": path])
                } else if let folder = params["folder"] as? String, let name = params["name"] as? String {
                    guard usable(folder), allowedName(name) else { fail(id, PluginProtocol.Code.refused, "not a working file a plugin may save"); return }
                    let (path, _) = try App.ops.writeNewFile(data, in: folder, name: name)
                    reply(id, ["path": path])
                } else {
                    fail(id, PluginProtocol.Code.badParams, "path, or folder and name")
                }
            } catch {
                fail(id, PluginProtocol.Code.failed, (error as? FileOpError)?.description ?? "\(error)")
            }

        case "host.template.render":
            // PhotoLab's variables (MetaTemplate: Photo Mechanic's names, fields, capture details) worked out
            // per picture: {items: [{path, text, seq}]} -> {texts: [String]} in the same order. The metadata is
            // read only when a text has a variable PhotoLab has to read for.
            guard let items = params["items"] as? [[String: Any]], items.count <= 5000 else { fail(id, PluginProtocol.Code.badParams, "items (at most 5000)"); return }
            // alpha.165: an item may carry "steps" (Find and Replace steps, FindReplaceStep's JSON; variables allowed
            // in them), run on the text after its variables: InstaBinder's caption presets.
            var paths: [String] = []
            var seen = Set<String>()
            var texts: [String] = []
            var stepsOf: [FindReplaceQuery?] = []
            for it in items {
                guard let p = it["path"] as? String, p.hasPrefix("/"), !VirtualPlaces.isVirtual(p) else { fail(id, PluginProtocol.Code.badParams, "path"); return }
                if seen.insert(p).inserted { paths.append(p) }
                texts.append(it["text"] as? String ?? "")
                let st = FindReplaceRecipes.decodeSteps(it["steps"])
                if st.isEmpty { stepsOf.append(nil) } else {
                    var q = FindReplaceQuery()
                    q.steps = Array(st.prefix(100))
                    stepsOf.append(q.problem == nil ? q : nil)
                }
            }
            let needed = texts.filter { MetaTemplate.hasToken($0) } + stepsOf.flatMap { $0?.variableTexts ?? [] }
            let recs = needed.isEmpty ? [:] : TemplateReads.records(paths, texts: needed)
            var tmpl = MetaTemplate()
            tmpl.colorNames = Prefs.colorClassNames
            tmpl.total = items.count
            var out: [String] = []
            for (i, it) in items.enumerated() {
                var t = texts[i]
                let p = it["path"] as? String ?? ""
                let seq = (it["seq"] as? NSNumber)?.intValue ?? (i + 1)
                let rec = recs[p] ?? [:]
                if MetaTemplate.hasToken(t) { t = tmpl.render(t, rec: rec, path: p, seq: seq) }
                if let q = stepsOf[i] {
                    let runner = FindReplaceRunner(q, render: { text, wrap in tmpl.render(text, rec: rec, path: p, seq: seq, wrap: wrap) })
                    t = runner.traceText(t).last ?? t
                }
                out.append(t)
            }
            reply(id, ["texts": out])

        case "host.watch":
            // alpha.113: {files} (replaces the earlier list; [] stops) -> ok. PhotoLab then sends the notice
            // "files.changed" {files} when any of them changes or goes missing (PluginWatch.swift).
            guard let files = strings(params["files"]), files.count <= 50000 else { fail(id, PluginProtocol.Code.badParams, "files (at most 50000)"); return }
            let wanted = files.filter { $0.hasPrefix("/") && !VirtualPlaces.isVirtual($0) }
            lock.lock()
            if watch == nil && !wanted.isEmpty {
                watch = PluginFileWatch { [weak self] changed in self?.send(["method": "files.changed", "params": ["files": changed]]) }
            }
            let w = watch
            lock.unlock()
            w?.set(wanted)
            reply(id, ["ok": true, "watching": wanted.count])

        case "host.room.join", "host.room.leave", "host.room.send":
            // alpha.120: the same file open in this plugin on several Macs (PluginRooms.swift; docs/PROTOCOL.md)
            guard let f = params["file"] as? String, f.hasPrefix("/"), !VirtualPlaces.isVirtual(f) else { fail(id, PluginProtocol.Code.badParams, "file"); return }
            switch method {
            case "host.room.join": reply(id, PluginRooms.shared.join(f, proc: self))
            case "host.room.leave": PluginRooms.shared.leave(f); reply(id, ["ok": true])
            default:
                guard let msg = params["msg"] as? [String: Any] else { fail(id, PluginProtocol.Code.badParams, "msg"); return }
                reply(id, PluginRooms.shared.send(f, to: params["to"] as? String ?? "", msg: msg))
            }

        case "host.paths.lab", "host.paths.local":
            // alpha.120: paths as other Macs can find them ({host, share, rel}; null for a local disk) and back
            // (this Mac's path; "" when no mounted volume has it) - for paths sent to the same plugin elsewhere.
            // alpha.121: also files in folders this Mac shares (its own disk, an attached drive)
            if method == "host.paths.lab" {
                guard let ps = strings(params["paths"]), ps.count <= 100000 else { fail(id, PluginProtocol.Code.badParams, "paths"); return }
                reply(id, ["items": ps.map { p -> Any in PluginRooms.labPath(p).map { $0.dict as Any } ?? NSNull() }])
            } else {
                guard let items = params["items"] as? [Any], items.count <= 100000 else { fail(id, PluginProtocol.Code.badParams, "items"); return }
                reply(id, ["paths": items.map { ($0 as? [String: Any]).flatMap(LabSharePath.init).flatMap(PluginRooms.localPath) ?? "" }])
            }

        case "host.lab.shared.get":
            // alpha.165: a list kept the same on every PhotoLab of the lab network (LabSharedStore): {collection} ->
            // {records: [{id, at, by, deleted, json}], lab: on/off}
            guard let c = params["collection"] as? String, LabShared.collections.contains(c) else { fail(id, PluginProtocol.Code.badParams, "collection"); return }
            reply(id, ["records": LabShared.encode(LabSharedStore.shared.records(c)), "lab": LabNetwork.shared.isOn])

        case "host.lab.shared.put":
            // {collection, id, json (absent or null = delete)} -> {ok, record}; the other Macs are told at once
            guard let c = params["collection"] as? String, LabShared.collections.contains(c),
                  let rid = params["id"] as? String, !rid.isEmpty, rid.count <= 100 else { fail(id, PluginProtocol.Code.badParams, "collection, id"); return }
            let json = params["json"] as? String
            guard let r = LabSharedStore.shared.put(c, id: rid, json: json) else { fail(id, PluginProtocol.Code.failed, "not kept (too large or too many)"); return }
            reply(id, ["ok": true, "record": r.dict])

        case "host.template.menu":
            // The Variables menu's groups, as PhotoLab's own windows show them.
            reply(id, ["groups": MetaTemplate.menu.map { g in ["group": g.group, "items": g.items.map { [$0.0, $0.1] }] as [String: Any] }])

        default:
            fail(id, PluginProtocol.Code.unknownMethod, "unknown method " + method)
        }
    }

    /// The front PhotoLab window's folder and selection (main thread). Not FTP, not Archives.
    static func frontSelection() -> [String: Any] {
        guard let pane = Faces.frontPane, !VirtualPlaces.isVirtual(pane.currentPath) else { return [:] }
        let sel = pane.list.selectedPaths().filter { $0.hasPrefix("/") }
        return ["folder": pane.currentPath, "selection": Array(sel.prefix(5000))]
    }

    private func report(_ r: BatchReport) -> [String: Any] {
        return ["done": r.done.map { $0.from }, "failed": r.failed.map { ["path": $0.path, "why": $0.error.description] },
                "notes": r.notes, "cancelled": r.cancelled, "summary": r.dialogSummary]
    }
}

/// The Plugins icon: a rounded box holding four smaller boxes (drawn, so it follows the theme).
enum PluginIcons {
    static func grid(size: CGFloat = 16) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let outer = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: size * 0.22, yRadius: size * 0.22)
            outer.lineWidth = max(1, size / 14)
            outer.stroke()
            let pad = size * 0.25, gap = size * 0.1
            let cell = (size - 2 * pad - gap) / 2
            for i in 0..<2 { for j in 0..<2 {
                let rr = NSRect(x: pad + CGFloat(i) * (cell + gap), y: pad + CGFloat(j) * (cell + gap), width: cell, height: cell)
                NSBezierPath(roundedRect: rr, xRadius: cell * 0.25, yRadius: cell * 0.25).fill()
            } }
            return true
        }
        img.isTemplate = true
        return img
    }

    /// For a plugin without its own icon.
    static let generic: NSImage = {
        let s: CGFloat = 64
        return NSImage(size: NSSize(width: s, height: s), flipped: false) { r in
            NSColor(calibratedWhite: 0.55, alpha: 1).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 4, dy: 4), xRadius: 14, yRadius: 14).fill()
            let g = PluginIcons.grid(size: 34)
            g.isTemplate = false
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            g.draw(in: NSRect(x: 15, y: 15, width: 34, height: 34))
            return true
        }
    }()
}
