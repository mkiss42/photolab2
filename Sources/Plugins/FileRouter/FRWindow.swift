// FRWindow.swift - File Router plugin: the window. It shows the File Router app's own page (index.html +
// ht-app.js, unchanged) in a WKWebView and answers what the app's Python side answered: the page's
// commands (settings, drops, decisions), Finder/PhotoLab drops with their real paths, dialogs and the
// Elvis login sheet, and asking before closing while work is unsaved or still running.

import AppKit
import WebKit

/// Hands the real paths of files dragged in (from PhotoLab's panes or the Finder) to the page, with the
/// pointer position (the page decides which drop zone they landed on). Other drags (rearranging zones)
/// keep WebKit's own behaviour.
final class FRWebView: WKWebView {
    weak var owner: FRWindow?
    private var lastXY: (CGFloat, CGFloat)?
    private var lastAt = Date.distantPast

    private func paths(_ s: NSDraggingInfo) -> [String] {
        let pb = s.draggingPasteboard
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls.map { $0.path } }
        return pb.propertyList(forType: NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType")) as? [String] ?? []
    }

    private func xy(_ s: NSDraggingInfo) -> (CGFloat, CGFloat) {
        let p = convert(s.draggingLocation, from: nil)
        return (p.x, isFlipped ? p.y : bounds.height - p.y)
    }

    private func over(_ s: NSDraggingInfo) {
        let (x, y) = xy(s)
        if let l = lastXY, abs(l.0 - x) + abs(l.1 - y) < 6, Date().timeIntervalSince(lastAt) < 0.25 { return }
        lastXY = (x, y); lastAt = Date()
        owner?.event("drag_over", ["x": Double(x), "y": Double(y)] as J)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if paths(sender).isEmpty { return super.draggingEntered(sender) }
        over(sender)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if paths(sender).isEmpty { return super.draggingUpdated(sender) }
        over(sender)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        lastXY = nil
        owner?.event("drag_leave", [:] as J)
        if let s = sender, paths(s).isEmpty { super.draggingExited(sender) }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !paths(sender).isEmpty { return true }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = paths(sender)
        if p.isEmpty { return super.performDragOperation(sender) }
        lastXY = nil
        let (x, y) = xy(sender)
        owner?.event("files_dropped", ["x": Double(x), "y": Double(y), "paths": p] as J)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let s = sender, paths(s).isEmpty { super.concludeDragOperation(sender) }
    }

    /// Right-click menus keep text editing items only (no Reload, Back, Inspect...).
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let browserTags: Set<Int> = [1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 23, 31]
        let titles = ["reload", "back", "forward", "stop", "open link", "download", "copy link", "open image", "copy image",
                      "open frame", "inspect element", "share", "open with"]
        var keep = menu.items.filter { item in
            if item.isSeparatorItem { return true }
            let t = item.title.lowercased()
            return !(browserTags.contains(item.tag) || titles.contains(where: { t.hasPrefix($0) }))
        }
        while let f = keep.first, f.isSeparatorItem { keep.removeFirst() }
        while let l = keep.last, l.isSeparatorItem { keep.removeLast() }
        menu.removeAllItems()
        for item in keep { menu.addItem(item) }
        super.willOpenMenu(menu, with: event)
    }
}

final class FRWindow: NSObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate, NSWindowDelegate {
    static var shared: FRWindow?

    let window: NSWindow
    private var web: FRWebView!
    private let services = FRMacServices()
    private(set) var engine: FREngine!
    private var stamp: Date?
    private var dirty = false
    private var ready = false
    private var pendingEvents: [String] = []
    private var logins: [String: (DispatchSemaphore, FRLocked<(String, String)?>)] = [:]
    private var requests: [String: (Bool, String?) -> Void] = [:]
    private var closing = false
    private let lock = NSLock()

    static func show() {
        if let s = shared { s.reveal(); return }
        let w = FRWindow()
        shared = w
        w.reveal()
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        services.window = self
        engine = FREngine(services: services, settings: FRConfig.load())
        stamp = FRWindow.settingsDate()
        window.title = "File Router"
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        if !window.setFrameUsingName("PhotoLabFileRouter") { window.center() }
        _ = window.setFrameAutosaveName("PhotoLabFileRouter")
        window.delegate = self
        applyWindowAppearance()
        let config = WKWebViewConfiguration()
        config.userContentController.add(FRWeakHandler(self), name: "fr")
        // alpha.64 (user): File Router in PhotoLab's colours, following its appearance settings; the layout stays.
        config.userContentController.addUserScript(WKUserScript(source: FRWindow.themeScript(), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        themeObserver = NotificationCenter.default.addObserver(forName: PluginKit.themeChanged, object: nil, queue: .main) { [weak self] _ in
            guard let s = self else { return }
            s.applyWindowAppearance()
            s.web.evaluateJavaScript(FRWindow.themeScript(), completionHandler: nil)
        }
        web = FRWebView(frame: window.contentView!.bounds, configuration: config)
        web.owner = self
        web.registerForDraggedTypes([NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType"), NSPasteboard.PasteboardType(rawValue: "public.file-url")])
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        web.allowsMagnification = false
        web.uiDelegate = self
        web.navigationDelegate = self
        window.contentView!.addSubview(web)
        let ui = (Bundle.main.resourcePath ?? "") + "/ui"
        web.loadFileURL(URL(fileURLWithPath: ui + "/index.html"), allowingReadAccessTo: URL(fileURLWithPath: ui))
        addMenus()
        PluginKit.shared.log("FROUTER-1 File Router window opened (\((engine.settings["zones"] as? [J] ?? []).count) zones)")
    }

    private var themeObserver: NSObjectProtocol?

    func applyWindowAppearance() {
        if #available(macOS 10.14, *) {
            switch PluginKit.shared.appearance {
            case "dark"?: window.appearance = NSAppearance(named: .darkAqua)
            case "light"?: window.appearance = NSAppearance(named: .aqua)
            default: window.appearance = nil
            }
        } else {
            window.appearance = PluginKit.shared.nsAppearance
        }
    }

    /// PhotoLab's theme as the page's colour variables (the page keeps its own layout).
    static func themeCSS() -> String {
        return PluginKit.pageThemeCSS()      // alpha.142: one theme for the plugins' pages (PluginKit)
    }

    static func themeScript() -> String {
        let css = themeCSS().replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return "(function(){var s=document.getElementById('pl-theme');if(!s){s=document.createElement('style');s.id='pl-theme';document.head.appendChild(s);}s.textContent='\(css)';})();"
    }

    func reveal() {
        PluginKit.keepBehind = false               // alpha.163: in front again - the "on top" rule is back
        if NSApp.isHidden { NSApp.unhide(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func settingsDate() -> Date? {
        return (try? FileManager.default.attributesOfItem(atPath: FRConfig.settingsPath))?[.modificationDate] as? Date
    }

    // MARK: Menus (keys only: the plugin has no menu bar of its own)

    private func addMenus() {
        guard let main = NSApp.mainMenu else { return }
        let m = NSMenu(title: "View")
        func add(_ t: String, _ k: String, _ sel: Selector) { let i = NSMenuItem(title: t, action: sel, keyEquivalent: k); i.target = self; m.addItem(i) }
        add("Drop Zones", "1", #selector(menuZones))
        add("History", "2", #selector(menuHistory))
        add("Settings", "3", #selector(menuSettings))
        add("Settings…", ",", #selector(menuSettings))
        add("Choose Files to Route…", "o", #selector(menuChoose))
        let it = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        it.submenu = m
        main.addItem(it)
    }
    @objc private func menuZones() { event("menu", "zones") }
    @objc private func menuHistory() { event("menu", "history") }
    @objc private func menuSettings() { event("menu", "settings") }
    @objc private func menuChoose() { event("menu", "choose") }

    // MARK: To the page (any thread)

    private func push(_ obj: J) {
        let js = "window.HT && window.HT.receive(\(FR.jsString(FR.json(obj))));"
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            if !s.ready { s.pendingEvents.append(js); return }
            s.web.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func event(_ name: String, _ data: Any) { push(["type": "event", "name": name, "data": data]) }

    // MARK: From the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, let msg = FR.parse(text) as? J else { return }
        let mid = msg["id"]
        let cmd = FR.str(msg["cmd"])
        let args = msg["args"] as? J ?? [:]
        switch cmd {
        case "ui_ready":
            ready = true
            for js in pendingEvents { web.evaluateJavaScript(js, completionHandler: nil) }
            pendingEvents.removeAll()
        case "dirty":
            dirty = FR.truthy(args["dirty"])
        case "login_answer":
            lock.lock(); let slot = logins[FR.str(args["request"])]; lock.unlock()
            if let s = slot {
                if let a = args["answer"] as? J { s.1.value = (FR.str(a["username"]), FR.str(a["password"])) }
                s.0.signal()
            }
        case "request_done":
            if let f = requests.removeValue(forKey: FR.str(args["id"])) { f(FR.truthy(args["ok"]), args["error"] as? String) }
        case "log":
            PluginKit.shared.log("W-FROUTER-9 the page reported a problem", warn: FR.str(args["level"]) == "error")
        case "backend":
            let method = FR.str(args["method"]), params = args["params"] as? J ?? [:]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let s = self else { return }
                var reply: J = ["type": "reply", "id": mid ?? NSNull()]
                do { reply["ok"] = true; reply["result"] = try s.backend(method, params) } catch {
                    reply["ok"] = false
                    reply["error"] = (error as? FRSettingsError)?.message ?? (error as? FRJobError)?.message ?? (error as? FRElvisError)?.message ?? "\(error)"
                }
                s.push(reply)
            }
        case "host":
            var reply: J = ["type": "reply", "id": mid ?? NSNull()]
            do { reply["ok"] = true; reply["result"] = try host(FR.str(args["command"]), args["args"] as? J ?? [:]) } catch {
                reply["ok"] = false
                reply["error"] = (error as? FRJobError)?.message ?? "\(error)"
            }
            push(reply)
        default:
            break
        }
    }

    /// The page's backend commands (on a background thread), as the app's backend.py.
    private func backend(_ method: String, _ p: J) throws -> Any {
        let e = engine!
        switch method {
        case "settings_get":
            reload()
            return ["settings": e.settings, "fields": FRMeta.allFieldLabels(), "default_required": FRMeta.defaultRequired(),
                    "base_types": FRConfig.baseExtensions, "extended_types": FRConfig.extendedExtensions,
                    "no_meta_types": FRConfig.noMetaTypes.map { ["key": $0.0, "label": $0.1.map { $0.uppercased() }.joined(separator: "/"), "exts": $0.1] as J },
                    "video_types": FRConfig.videoExtensions] as J
        case "settings_save":
            let s = try save(p["settings"] as? J ?? [:])
            PluginKit.shared.log("FROUTER-3 settings saved (dry run \(FR.truthy(s["dry_run"]) ? "on" : "off"), \((s["zones"] as? [J] ?? []).count) zones)")
            return ["settings": s] as J
        case "arrange":
            reload()
            return ["settings": try save(try FRConfig.arrange(e.settings, order: (p["order"] as? [Any])?.map { FR.str($0) }, layout: p["layout"] as? J))] as J
        case "routes_export":
            return try exportRoutes()
        case "routes_import":
            return try importRoutes()
        case "path_status":
            let path = FRConfig.expandLocal(FR.strip(FR.str(p["path"])))
            if path.isEmpty { return ["exists": false, "writable": false] as J }
            var d: ObjCBool = false
            let isDir = FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
            return ["exists": isDir, "writable": isDir && FileManager.default.isWritableFile(atPath: path)] as J
        case "test_connection":
            return try e.testConnection()
        case "start":
            reload()
            return try e.start(FR.str(p["zone"]), (p["paths"] as? [Any] ?? []).map { FR.str($0) })
        case "resolve":
            return try e.resolve(FR.str(p["job"]), FR.str(p["choice"]))
        case "cancel":
            // alpha.164 (user): Stop by accident - asked first while files are being uploaded
            if let c = e.current(), FR.str(c["stage"]) == "uploading", let cur = c["current"] as? J, (FR.int(cur["index"]) ?? 0) > 1 {
                let n = (FR.int(cur["index"]) ?? 1) - 1, total = FR.int(cur["count"]) ?? 0
                let stop: Bool = DispatchQueue.main.sync { () -> Bool in
                    let a = PluginAlert()
                    a.messageText = "Stop the upload?"
                    a.informativeText = "\(n) of \(total) file(s) are already in Elvis and stay there. Dropping the same files again later goes on from where it stopped."
                    a.addButton(withTitle: "Keep Uploading")
                    a.addButton(withTitle: "Stop")
                    return a.runModal() == .alertSecondButtonReturn
                }
                if !stop { return ["ok": false, "kept": true] as J }
            }
            return e.cancel(FR.str(p["job"]))
        case "clear_queue":
            return e.clearQueue()
        case "current":
            return ["job": e.current() ?? NSNull()] as J
        case "history":
            return ["history": e.history()] as J
        case "exiftool_version":
            return ["version": "PhotoLab"] as J
        default:
            throw FRJobError("unknown command \(method)")
        }
    }

    /// Settings saved meanwhile by the File Router app: picked up, unless a drop is being routed.
    func reload() {
        if engine.busy { return }
        let st = FRWindow.settingsDate()
        if st != stamp { engine.settings = FRConfig.load(); stamp = st }
    }

    private func save(_ s: J) throws -> J {
        let clean = try FRConfig.validate(s)
        for (path, text) in FRConfig.files(clean) {
            if !services.writeShared(path, text) { throw FRSettingsError("PhotoLab could not save the settings. Nothing was changed.") }
        }
        engine.settings = clean
        stamp = FRWindow.settingsDate()
        return clean
    }

    private func host(_ command: String, _ a: J) throws -> Any {
        switch command {
        case "choose_files":
            // alpha.60: PhotoLab's own chooser, never the system's open panel.
            let folders = FR.truthy(a["folders"]), both = FR.truthy(a["both"])
            let types = (a["types"] as? [Any] ?? []).map { FR.str($0) }
            let picked = PluginKit.shared.choose(["title": folders && !both ? "Choose Folders" : "Choose Files", "prompt": "Choose",
                                                  "message": FR.str(a["prompt"]), "files": both || !folders, "folders": folders || both,
                                                  "multiple": a["multiple"] == nil || FR.truthy(a["multiple"]), "types": types])
            return ["paths": picked] as J
        case "open_folder":
            let p = FRConfig.expandLocal(FR.str(a["path"]))
            var d: ObjCBool = false
            guard !p.isEmpty, FileManager.default.fileExists(atPath: p, isDirectory: &d), d.boolValue else {
                throw FRJobError("“\(FR.str(a["path"]))” isn't available. If it's on a server, connect to it first.")
            }
            PluginKit.shared.reveal(p, open: true)       // alpha.60: in PhotoLab, not the Finder
            return ["ok": true] as J
        case "targets":
            return ["targets": FRMacServices.targets()] as J
        case "open_url":
            if let u = URL(string: FR.str(a["url"])), let sc = u.scheme?.lowercased(), ["http", "https", "mailto"].contains(sc) { _ = NSWorkspace.shared.open(u) }
            return ["ok": true] as J
        default:
            throw FRJobError("not available in the File Router plugin: \(command)")
        }
    }

    // MARK: The login sheet (asked from a job's thread; waits for the answer)

    func askLogin(name: String, purpose: String, user: String, message: String) -> (String, String)? {
        let rid = FR.shortID()
        let sem = DispatchSemaphore(value: 0)
        let box = FRLocked<(String, String)?>(nil)
        lock.lock(); logins[rid] = (sem, box); lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.reveal() }
        event("login_request", ["request": rid, "name": name, "purpose": purpose, "username": user, "message": message] as J)
        sem.wait()
        lock.lock(); logins.removeValue(forKey: rid); lock.unlock()
        guard let a = box.value, !a.0.isEmpty, !a.1.isEmpty else { return nil }
        return a
    }

    // MARK: Hide in the background / stay on top (alpha.157, user)

    private var promptedJobs = Set<String>()
    private var hiddenJob: String?
    private var topJob: String?
    private var lastBusy = false
    private var lastBusyText = ""
    private var sleepToken: NSObjectProtocol?
    private var offered = false
    private var hideWhenRunning = false      // hidden job came back for a question: hide again once answered

    /// Every snapshot of a job, on the main thread: asks once per job, when it starts, whether to hide File
    /// Router (alert when done) or keep its window on top; tells PhotoLab while a job runs (no update then).
    func jobSeen(_ job: J) {
        let id = FR.str(job["job"]), stage = FR.str(job["stage"])
        let ended = ["done", "error", "cancelled"].contains(stage)
        let b = engine?.busy ?? false
        // alpha.164: PhotoLab is told how far it is (its Quit asks first), and the Mac doesn't sleep meanwhile
        var text = ""
        if b {
            if stage == "uploading", let c = job["current"] as? J {
                text = "uploading \(FR.int(c["index"]) ?? 0) of \(FR.int(c["count"]) ?? 0) file(s) to Elvis"
            } else {
                text = "routing a drop"
            }
        }
        if b != lastBusy || text != lastBusyText {
            lastBusy = b
            lastBusyText = text
            PluginKit.shared.setBusy(b ? text : nil)
        }
        if b && sleepToken == nil {
            sleepToken = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "File Router is routing a drop")
        } else if !b, let t = sleepToken {
            ProcessInfo.processInfo.endActivity(t)
            sleepToken = nil
        }
        guard !id.isEmpty else { return }
        if ended {
            if topJob == id { topJob = nil; window.level = .normal }
            if hiddenJob == id {
                hiddenJob = nil
                hideWhenRunning = false
                PluginKit.keepBehind = false
                finishedWhileHidden(job)
            }
            promptedJobs.insert(id)
            return
        }
        if hiddenJob == id {
            if stage == "halted" {
                if !hideWhenRunning { hideWhenRunning = true; reveal(); NSApp.requestUserAttention(.criticalRequest) }
            } else if hideWhenRunning {
                hideWhenRunning = false
                sendBehind()
            }
        }
        if promptedJobs.contains(id) { return }
        promptedJobs.insert(id)
        DispatchQueue.main.async { [weak self] in self?.askHide(id) }
    }

    private func askHide(_ id: String) {
        guard let cur = engine?.current(), FR.str(cur["job"]) == id, !["done", "error", "cancelled"].contains(FR.str(cur["stage"])) else { return }
        let zone = (engine.settings["zones"] as? [J] ?? []).first { FR.str($0["name"]) == FR.str(cur["zone"]) }
        let pace = zone.map { FRPace.of($0) } ?? 0, wait = zone.map { FR.truthy($0["pace_wait"]) } ?? false
        let a = PluginAlert()
        a.messageText = "Hide process in background and alert me when done?"
        var how: [String] = []
        if pace > 0 { how.append(FRPace.human(pace) + " between files") }
        if wait { how.append("waits for each Elvis preview") }
        let paced: String = how.isEmpty ? "" : "This route is paced (" + how.joined(separator: ", ") + "): it can take a while. "
        a.informativeText = paced + "OK puts File Router\u{2019}s windows behind PhotoLab\u{2019}s (click them, the Dock or Command-Tab to look in); they come to the front by themselves if the drop needs an answer, and when it\u{2019}s done."
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "No, stay on top")
        let r = a.runModal()
        guard let now = engine?.current(), FR.str(now["job"]) == id, !["done", "error", "cancelled"].contains(FR.str(now["stage"])) else { return }
        if r == .alertFirstButtonReturn {
            hiddenJob = id
            topJob = nil
            window.level = .normal
            PluginKit.shared.log("FROUTER-22 job hidden in the background")
            if FR.str(now["stage"]) != "halted" { sendBehind() } else { hideWhenRunning = true }
        } else {
            topJob = id
            hiddenJob = nil
            window.level = .floating
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// alpha.161 (user): "hide" means behind PhotoLab's windows, not hidden: PhotoLab (the program that started
    /// this plugin) comes to the front; File Router's windows stay open behind it (Dock, Command-Tab or a click bring
    /// them back).
    private func sendBehind() {
        PluginKit.keepBehind = true                // alpha.163 (user): the "on top" rule is off while the job runs
        window.level = .normal
        let parent = getppid()
        if parent > 1, let app = NSRunningApplication(processIdentifier: parent) {
            app.activate(options: [.activateIgnoringOtherApps])
        } else {
            window.orderBack(nil)
        }
    }

    /// The job ended while File Router was hidden: show it and say how it went (Turnover says it itself).
    private func finishedWhileHidden(_ job: J) {
        reveal()
        NSApp.requestUserAttention(.informationalRequest)
        if FRRoute.busy { return }
        let sum = job["summary"] as? J ?? [:]
        let a = PluginAlert()
        let stage = FR.str(job["stage"])
        a.messageText = stage == "done" ? "File Router: the drop is done" : (stage == "cancelled" ? "File Router: the drop was stopped" : "File Router: the drop stopped with a problem")
        let text = FR.str(sum["text"])
        a.informativeText = String((text.isEmpty ? FR.str(job["step"]) : text).prefix(600))
        a.addButton(withTitle: "OK")
        DispatchQueue.main.async { _ = a.runModal() }
    }

    /// alpha.164: the run record of a drop that didn't finish - offered once when File Router opens.
    func offerToContinue() {
        guard !offered, let r = FREngine.runRecord(), !(engine?.busy ?? false) else { return }
        offered = true
        let zoneName = FR.str(r["zone_name"]), done = FR.int(r["done"]) ?? 0, total = FR.int(r["total"]) ?? 0
        let paths = (r["paths"] as? [Any] ?? []).map { FR.str($0) }
        let a = PluginAlert()
        a.messageText = "A drop to \u{201C}\(zoneName)\u{201D} didn\u{2019}t finish"
        a.informativeText = "It stopped \(FR.str(r["when"]).isEmpty ? "" : "(" + FR.str(r["when"]) + ") ")after \(done) of \(total) file(s). Continue sends the rest; what is already in Elvis is skipped without questions."
        a.addButton(withTitle: "Continue")
        a.addButton(withTitle: "Later")
        a.addButton(withTitle: "Forget It")
        let c = a.runModal()
        if c == .alertThirdButtonReturn { engine.clearRunRecord(); PluginKit.shared.log("FROUTER-24 an unfinished drop was forgotten"); return }
        guard c == .alertFirstButtonReturn else { return }
        reload()
        let s = engine.settings
        guard let zone = (s["zones"] as? [J] ?? []).first(where: { FR.str($0["id"]) == FR.str(r["zone"]) }) else {
            let b = PluginAlert(); b.messageText = "That drop zone isn\u{2019}t here any more"; b.informativeText = "Drop the files again on the zone you want."; b.addButton(withTitle: "OK"); b.runModal()
            return
        }
        do {
            _ = try engine.start(FR.str(zone["id"]), paths, options: r["options"] as? J ?? [:])
            PluginKit.shared.log("FROUTER-25 an unfinished drop continued")
        } catch {
            let b = PluginAlert(); b.messageText = "It couldn\u{2019}t start"; b.informativeText = (error as? FRSettingsError)?.message ?? "\(error)"; b.addButton(withTitle: "OK"); b.runModal()
        }
    }

    // MARK: Export / import routes (alpha.156, user)

    /// On the backend's thread; the dialogs on the main thread.
    private func exportRoutes() throws -> J {
        reload()
        let zones = FRRoutesIO.exportable(engine.settings)
        if zones.isEmpty { throw FRSettingsError("There are no routes to export yet: the built-in \u{201C}Jobs\u{201D} zone is on every File Router.") }
        let picked: [String]? = DispatchQueue.main.sync { () -> [String]? in
            self.pickRoutes(zones.map { (FR.str($0["id"]), FR.str($0["name"]), FRRoutesIO.describe($0), "") },
                            title: "Export Routes", message: "The routes to put in the file. Logins are never exported: whoever imports signs in to Elvis with their own.",
                            button: "Export\u{2026}")
        }
        guard let ids = picked, !ids.isEmpty else { return ["cancelled": true] as J }
        let dest = PluginKit.shared.choose(["title": "Export Routes", "prompt": "Export", "files": true, "saveName": FRRoutesIO.fileName,
                                            "message": "Where to save the routes file"]).first
        guard let d = dest else { return ["cancelled": true] as J }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let doc = FRRoutesIO.exportDoc(engine.settings, ids: ids, date: fmt.string(from: Date()))
        let data = Data(FR.json(doc, pretty: true).utf8)
        // never over another file: if the name is taken by now, PhotoLab gives the new file a free name
        let r = PluginKit.shared.callAndWait("host.files.writeNew", ["folder": (d as NSString).deletingLastPathComponent, "name": FR.base(d),
                                                                     "data": data.base64EncodedString(), "replace": false], timeout: 120)
        guard let path = r.result?["path"] as? String else {
            throw FRSettingsError("PhotoLab could not save the routes file: \(r.message ?? "unknown problem"). Nothing was changed.")
        }
        PluginKit.shared.foldersChanged([(path as NSString).deletingLastPathComponent])
        PluginKit.shared.log("FROUTER-20 routes exported (\(ids.count))")
        return ["exported": ids.count, "name": FR.base(path)] as J
    }

    private func importRoutes() throws -> J {
        if dirty { throw FRSettingsError("Save or discard your settings changes first, then import.") }
        guard let file = PluginKit.shared.choose(["title": "Import Routes", "prompt": "Import", "files": true, "folders": false, "types": ["json"],
                                                  "message": "A routes file made with Export Routes\u{2026} in someone\u{2019}s File Router"]).first else {
            return ["cancelled": true] as J
        }
        guard let data = FileManager.default.contents(atPath: file) else {
            throw FRSettingsError("The routes file could not be read. Nothing was changed.")
        }
        let incoming = try FRRoutesIO.parse(data)
        reload()
        let current = engine.settings
        let plan = FRRoutesIO.plan(incoming, current: current)
        // folders a shortcut copies into that this Mac can't see (looked at here, off the main thread)
        let missing: [Bool] = plan.map { item in
            guard FR.str(item.zone["mode"]) == "shortcut" else { return false }
            var isDir: ObjCBool = false
            return !(FileManager.default.fileExists(atPath: FRConfig.expandLocal(FR.str(item.zone["path"])), isDirectory: &isDir) && isDir.boolValue)
        }
        let decisions: [(FRRoutesIO.Item, FRRoutesIO.Choice)]? = DispatchQueue.main.sync { () -> [(FRRoutesIO.Item, FRRoutesIO.Choice)]? in
            let rows = plan.enumerated().map { pair -> (String, String, String, String) in
                let i = pair.offset, it = pair.element
                var note = it.clash == nil ? "" : "already here"
                if missing[i] { note += (note.isEmpty ? "" : "; ") + "that folder isn\u{2019}t on this Mac (or not mounted)" }
                return (String(i), it.name, FRRoutesIO.describe(it.zone), note)
            }
            guard let picked = self.pickRoutes(rows, title: "Import Routes",
                                               message: "The routes in \u{201C}\(FR.base(file))\u{201D}. Check where each one sends files before using it on this Mac.",
                                               button: "Import") else { return nil }
            var out: [(FRRoutesIO.Item, FRRoutesIO.Choice)] = []
            var forAll: FRRoutesIO.Choice?
            for (i, it) in plan.enumerated() where picked.contains(String(i)) {
                if it.clash == nil { out.append((it, .add)); continue }
                if let c = forAll { out.append((it, c)); continue }
                let a = PluginAlert()
                a.messageText = "\u{201C}\(it.name)\u{201D} is already a route here"
                a.informativeText = "Replace it with the imported one (same place on the Drop zones tab), keep both (the imported one gets a new name), or skip it?"
                a.addButton(withTitle: "Replace")
                a.addButton(withTitle: "Keep Both")
                a.addButton(withTitle: "Skip")
                var same: NSButton?
                if plan.filter({ $0.clash != nil }).count > 1 {
                    let cb = NSButton(checkboxWithTitle: "Do the same for the other routes already here", target: nil, action: nil)
                    cb.frame = NSRect(x: 0, y: 0, width: 360, height: 20)
                    a.accessoryView = cb
                    same = cb
                }
                let r = a.runModal()
                let c: FRRoutesIO.Choice = r == .alertFirstButtonReturn ? .replace : (r == .alertSecondButtonReturn ? .keepBoth : .skip)
                if same?.state == .on { forAll = c }
                out.append((it, c))
            }
            return out
        }
        guard let ds = decisions, ds.contains(where: { $0.1 != .skip }) else { return ["cancelled": true] as J }
        let merged = try FRRoutesIO.merge(current, ds)
        let saved = try save(merged)
        let n = ds.filter { $0.1 != .skip }.count
        PluginKit.shared.log("FROUTER-21 routes imported (\(n))")
        return ["settings": saved, "imported": n] as J
    }

    /// A list of routes with checkboxes (all on): the ids of those left on, or nil (Cancel). Rows: (id, name, where, note).
    private func pickRoutes(_ rows: [(String, String, String, String)], title: String, message: String, button: String) -> [String]? {
        let a = PluginAlert()
        a.messageText = title
        a.informativeText = message
        let rowH: CGFloat = 40
        let w: CGFloat = 480
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: w, height: rowH * CGFloat(rows.count)))
        var boxes: [(String, NSButton)] = []
        for (i, r) in rows.enumerated() {
            let y = doc.frame.height - rowH * CGFloat(i + 1)
            let cb = NSButton(checkboxWithTitle: r.1, target: nil, action: nil)
            cb.state = .on
            cb.font = NSFont.boldSystemFont(ofSize: 12)
            cb.frame = NSRect(x: 0, y: y + 18, width: w, height: 18)
            let sub = NSTextField(labelWithString: r.2 + (r.3.isEmpty ? "" : "  \u{2014}  " + r.3))
            sub.font = NSFont.systemFont(ofSize: 11)
            sub.textColor = r.3.contains("isn\u{2019}t on this Mac") ? NSColor.systemOrange : NSColor.secondaryLabelColor
            sub.lineBreakMode = .byTruncatingMiddle
            sub.frame = NSRect(x: 20, y: y + 2, width: w - 20, height: 15)
            sub.toolTip = sub.stringValue
            doc.addSubview(cb)
            doc.addSubview(sub)
            boxes.append((r.0, cb))
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: w, height: min(rowH * CGFloat(rows.count), 320)))
        scroll.hasVerticalScroller = rows.count > 8
        scroll.drawsBackground = false
        scroll.documentView = doc
        doc.scroll(NSPoint(x: 0, y: doc.frame.height))
        a.accessoryView = scroll
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return boxes.filter { $0.1.state == .on }.map { $0.0 }
    }

    // MARK: Closing

    /// alpha.148 (user): Turnover closes File Router's window when its drop has finished. Unsaved settings keep it
    /// open (nothing is lost); a job still winding down is waited for a moment.
    func closeAfterRoute(tries: Int = 10) {
        if dirty || !window.isVisible { return }
        if engine.busy {
            if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.closeAfterRoute(tries: tries - 1) } }
            return
        }
        closing = true
        window.close()
        closing = false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closing { return true }
        if engine.busy {
            let a = PluginAlert()
            a.messageText = "Close File Router while a drop is still being routed?"
            a.informativeText = "Closing stops it. Files already uploaded stay in Elvis, files already copied stay where they are."
            a.addButton(withTitle: "Keep Working")
            a.addButton(withTitle: "Close Anyway")
            if a.runModal() != .alertSecondButtonReturn { return false }
            _ = engine.clearQueue()
            if let c = engine.current() { _ = engine.cancel(FR.str(c["job"])) }
        }
        if dirty {
            let a = PluginAlert()
            a.messageText = "Save your File Router settings before closing?"
            a.informativeText = "You changed settings without saving them."
            a.addButton(withTitle: "Save")
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Don't Save")
            let r = a.runModal()
            if r == .alertSecondButtonReturn { return false }
            if r == .alertFirstButtonReturn {
                let rid = FR.shortID()
                requests[rid] = { [weak self] ok, err in
                    guard let s = self else { return }
                    if ok { s.closing = true; s.window.close() } else { s.event("toast", "Settings not saved: \(err ?? "error")") }
                }
                push(["type": "request", "id": rid, "name": "save", "data": [:] as J])
                return false
            }
        }
        return true
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if !dirty && !engine.busy && FRWindow.settingsDate() != stamp {
            DispatchQueue.global().async { [weak self] in
                self?.reload()
                self?.event("settings_changed", [:] as J)
            }
        }
    }

    // MARK: Page dialogs (alert / confirm), new windows -> default browser

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = PluginAlert()
        a.messageText = String(message.prefix(2000))
        a.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = PluginAlert()
        a.messageText = String(message.prefix(2000))
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url, let sc = u.scheme?.lowercased(), ["http", "https", "mailto"].contains(sc) { _ = NSWorkspace.shared.open(u) }
        return nil
    }

    /// The page never navigates away from itself.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
    }
}

/// WKUserContentController keeps its handler strongly; this breaks the cycle.
final class FRWeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}
