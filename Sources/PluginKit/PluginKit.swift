// PluginKit.swift
// Plugins (P23, alpha.53): the plugin side of PhotoLab's plugin protocol (docs/PROTOCOL.md section 2).
// Every plugin program builds this in (with Sources/Core/PluginProtocol.swift). PhotoLab starts the
// plugin and talks on its stdin/stdout, one JSON object per line; the plugin shows its own window
// (no Dock icon) and asks PhotoLab for anything that changes a file (host.* methods): a plugin never
// changes files itself (CLAUDE.md rules 2 and 3).
//
// Nothing may be printed to stdout except protocol lines (use PluginKit.shared.log, or stderr).

import AppKit

/// A thread-safe counter / flag.
final class PluginAtomicInt {
    private let lock = NSLock()
    private var v: Int
    init(_ value: Int = 0) { v = value }
    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

/// The answer to a host call.
enum PluginReply {
    case ok([String: Any])
    case failure(code: String, message: String)

    var result: [String: Any]? { if case .ok(let r) = self { return r }; return nil }
    var message: String? { if case .failure(_, let m) = self { return m }; return nil }
}

final class PluginKit {
    static let shared = PluginKit()

    /// Set by the plugin: its name and version (for describe).
    var name = "Plugin"
    var version = "1"
    /// Called on the main thread when PhotoLab asks to open the plugin (its window).
    var onRun: (([String: Any]) -> Void)?
    /// alpha.113: notices from PhotoLab this kit does not handle itself (e.g. "files.changed" {files} after
    /// host.watch), on the main thread.
    var onNotice: ((String, [String: Any]) -> Void)?
    /// "dark" / "light", from PhotoLab.
    private(set) var appearance: String?
    /// alpha.64: PhotoLab's theme colours (hex), from describe/run and the "appearance" notice.
    private(set) var theme: [String: Any] = [:]
    static let themeChanged = Notification.Name("PhotoLabPluginThemeChanged")
    /// PhotoLab's version (from describe).
    private(set) var hostVersion = "?"
    /// The protocol PhotoLab speaks.
    private(set) var hostProtocol = 0

    private let outLock = NSLock()
    private let lock = NSLock()
    private var nextID = 1
    private var waiting: [Int: (PluginReply) -> Void] = [:]
    private var progressHandlers: [Int: ([String: Any]) -> Void] = [:]
    private var started = false

    // MARK: Start

    func start() {
        if started { return }
        started = true
        let reader = PluginProtocol.LineReader()
        let t = Thread { [weak self] in
            let input = FileHandle.standardInput
            while true {
                let d = input.availableData
                if d.isEmpty { break }                   // PhotoLab closed the pipe: it quit
                for m in reader.feed(d) { self?.handle(m) }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        t.name = "PluginKit stdin"
        t.start()
    }

    private func send(_ obj: [String: Any]) {
        guard let d = PluginProtocol.encode(obj) else { return }
        outLock.lock()
        FileHandle.standardOutput.write(d)
        outLock.unlock()
    }

    private func handle(_ m: [String: Any]) {
        if let method = m["method"] as? String {
            let id = m["id"] as? Int
            let params = m["params"] as? [String: Any] ?? [:]
            switch method {
            case "describe":
                hostVersion = params["hostVersion"] as? String ?? "?"
                hostProtocol = (params["protocol"] as? NSNumber)?.intValue ?? 0
                appearance = params["appearance"] as? String
                if let t = params["theme"] as? [String: Any] { theme = t }
                reply(id, ["name": name, "version": version, "protocol": PluginProtocol.version,
                           "capabilities": [["id": "window", "title": name]]])
            case "run":
                if let a = params["appearance"] as? String { appearance = a }
                if let t = params["theme"] as? [String: Any] { theme = t }
                let inputs = params["inputs"] as? [String: Any] ?? [:]
                DispatchQueue.main.async { [weak self] in
                    NSApp.activate(ignoringOtherApps: true)
                    self?.onRun?(inputs)
                }
                reply(id, ["ok": true])
            case "appearance":
                // alpha.64: PhotoLab's theme changed (a notice; no answer).
                if let a = params["appearance"] as? String { appearance = a }
                if let t = params["theme"] as? [String: Any] { theme = t }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: PluginKit.themeChanged, object: nil)
                    for w in NSApp.windows { PluginKit.applyTheme(to: w) }
                }
                if let id = id { reply(id, ["ok": true]) }
            case "shutdown":
                reply(id, ["ok": true])
                DispatchQueue.main.async { NSApp.terminate(nil) }
            case "cancel":
                reply(id, ["ok": true])
            default:
                if let id = id { send(["id": id, "error": ["code": PluginProtocol.Code.unknownMethod, "message": "unknown method " + method]]) }
                else { DispatchQueue.main.async { [weak self] in self?.onNotice?(method, params) } }
            }
            return
        }
        if let ev = m["event"] as? String {
            if ev == "progress", let p = m["params"] as? [String: Any], let call = p["call"] as? Int {
                lock.lock(); let h = progressHandlers[call]; lock.unlock()
                h?(p)
            }
            return
        }
        guard let id = m["id"] as? Int else { return }
        lock.lock()
        let done = waiting.removeValue(forKey: id)
        progressHandlers.removeValue(forKey: id)
        lock.unlock()
        if let e = m["error"] as? [String: Any] {
            done?(.failure(code: e["code"] as? String ?? PluginProtocol.Code.failed, message: e["message"] as? String ?? "failed"))
        } else {
            done?(.ok(m["result"] as? [String: Any] ?? [:]))
        }
    }

    private func reply(_ id: Int?, _ result: [String: Any]) {
        guard let id = id else { return }
        send(["id": id, "result": result])
    }

    // MARK: Calling PhotoLab

    /// Asks PhotoLab (asynchronously; `done` on a background thread). Returns the call's id (for cancel).
    @discardableResult
    func call(_ method: String, _ params: [String: Any], progress: (([String: Any]) -> Void)? = nil,
              done: @escaping (PluginReply) -> Void) -> Int {
        lock.lock()
        let id = nextID
        nextID += 1
        waiting[id] = done
        if let p = progress { progressHandlers[id] = p }
        lock.unlock()
        send(["id": id, "method": method, "params": params])
        return id
    }

    /// Asks PhotoLab and waits (never on the main thread: PhotoLab may ask the user something meanwhile).
    func callAndWait(_ method: String, _ params: [String: Any], timeout: Double = 600,
                     progress: (([String: Any]) -> Void)? = nil) -> PluginReply {
        precondition(!Thread.isMainThread, "PluginKit.callAndWait on the main thread")
        let sem = DispatchSemaphore(value: 0)
        var out: PluginReply = .failure(code: PluginProtocol.Code.timeout, message: "PhotoLab did not answer in time")
        let id = call(method, params, progress: progress) { r in out = r; sem.signal() }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            lock.lock(); waiting.removeValue(forKey: id); progressHandlers.removeValue(forKey: id); lock.unlock()
            send(["method": "host.cancel", "params": ["call": id]])
        }
        return out
    }

    /// Stops a running host call (between files; PhotoLab answers it as cancelled).
    func cancel(_ call: Int) { send(["method": "host.cancel", "params": ["call": call]]) }

    /// A line in PhotoLab's log (ASCII, no file or folder names - the user's rule).
    /// alpha.157 (protocol, host.busy): tells PhotoLab the plugin is busy with something an update must not cut
    /// off ("routing a drop to Elvis"), or nil when done. PhotoLab forgets it when the plugin ends.
    func setBusy(_ what: String?) {
        send(["method": "host.busy", "params": what.map { ["what": $0] } ?? [:]])
    }

    func log(_ text: String, warn: Bool = false) {
        send(["method": "host.log", "params": ["level": warn ? "warn" : "info", "text": text]])
    }

    /// Tells PhotoLab these folders changed (its panes read them again). Only for renames, moves, copies
    /// and removals: metadata written through host.meta.write is refreshed by PhotoLab by itself, picture
    /// by picture (a folder read again costs a listing on the share).
    func foldersChanged(_ folders: [String]) {
        send(["method": "host.foldersChanged", "params": ["folders": folders]])
    }

    // MARK: alpha.57 (protocol 3): what PhotoLab already holds, handed over - read it from PhotoLab
    // before reading a file yourself (the lab's shares are busy). Off the main thread.

    /// The front PhotoLab window's folder and selected items (also in onRun's inputs).
    func selection() -> (folder: String?, items: [String]) {
        guard hostProtocol >= 3, let r = callAndWait("host.selection", [:], timeout: 10).result else { return (nil, []) }
        return (r["folder"] as? String, r["selection"] as? [String] ?? [])
    }

    /// alpha.60: shows a file (in its folder) or, with open, a folder's contents in a PhotoLab window.
    func reveal(_ path: String, open: Bool = false) {
        call("host.reveal", ["path": path, "open": open], done: { _ in })
    }

    /// alpha.60: PhotoLab's own chooser (never the system's open panel - the user's rule). Options as host.choose:
    /// title, prompt, message, start, folders, files, types, multiple, saveName. Returns the chosen paths
    /// ([] = cancelled). Safe on the main thread: the plugin's windows keep drawing while PhotoLab asks.
    func choose(_ options: [String: Any]) -> [String] {
        if !Thread.isMainThread {
            return callAndWait("host.choose", options, timeout: 3600).result?["paths"] as? [String] ?? []
        }
        let done = PluginAtomicInt()
        var out: [String] = []
        let lockOut = NSLock()
        call("host.choose", options) { r in
            lockOut.lock(); out = r.result?["paths"] as? [String] ?? []; lockOut.unlock()
            done.value = 1
        }
        while done.value == 0 { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
        NSApp.activate(ignoringOtherApps: true)
        lockOut.lock(); defer { lockOut.unlock() }
        return out
    }

    /// A picture as PhotoLab has it (its thumbnail / preview cache, else the embedded preview), JPEG.
    func picture(_ path: String, maxPixels: Int = 1024) -> NSImage? {
        guard hostProtocol >= 3, let r = callAndWait("host.picture", ["path": path, "maxPixels": maxPixels], timeout: 60).result,
            let b = r["jpeg"] as? String, let d = Data(base64Encoded: b) else { return nil }
        return NSImage(data: d)
    }

    /// Metadata as PhotoLab reads it (its own fast reader): path -> {MetaField name: value, rating, colorClass}.
    func metaRead(_ files: [String]) -> [String: [String: Any]] {
        guard hostProtocol >= 3, let r = callAndWait("host.meta.read", ["files": files], timeout: 120 + Double(files.count) / 10).result else { return [:] }
        return r["records"] as? [String: [String: Any]] ?? [:]
    }
}

/// The plugin program's start: an app with no Dock icon whose window PhotoLab opens.
enum PluginApp {
    final class Delegate: NSObject, NSApplicationDelegate {
        /// alpha.56: a plugin that works in the background (BinderDrop watching a folder) keeps running
        /// with its window closed, until PhotoLab quits or the plugin quits itself.
        var keepRunning = false
        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return !keepRunning }
    }
    private static let delegate = Delegate()

    /// `selfTest`: run by `--selftest` (CI), returns the exit code.
    /// `photoLabLook` (alpha.142, user): the plugin's windows and dialogs in PhotoLab's own look (PluginStyler).
    static func run(name: String, version: String, onRun: @escaping ([String: Any]) -> Void, selfTest: (() -> Int32)? = nil,
                    keepRunningWithoutWindows: Bool = false, photoLabLook: Bool = false) -> Never {
        PluginKit.photoLabLook = photoLabLook
        if CommandLine.arguments.contains("--selftest") { exit(selfTest?() ?? 0) }
        if CommandLine.arguments.contains("--version") { print("\(name) \(version)"); exit(0) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        delegate.keepRunning = keepRunningWithoutWindows
        app.delegate = delegate
        app.mainMenu = menu(name)
        let kit = PluginKit.shared
        kit.name = name
        kit.version = version
        kit.onRun = onRun
        PluginKit.watchWindows()      // alpha.64: theme scroll bars and appearance on every window
        kit.start()
        app.run()
        exit(0)
    }

    /// Not shown (no Dock icon / menu bar of its own), but its keys work: Cmd-W, copy and paste, Cmd-Q.
    private static func menu(_ name: String) -> NSMenu {
        let main = NSMenu()
        func sub(_ title: String, _ items: [(String, Selector?, String)]) {
            let m = NSMenu(title: title)
            for (t, a, k) in items {
                if t == "-" { m.addItem(NSMenuItem.separator()); continue }
                m.addItem(NSMenuItem(title: t, action: a, keyEquivalent: k))
            }
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            it.submenu = m
            main.addItem(it)
        }
        sub(name, [("Quit " + name, #selector(NSApplication.terminate(_:)), "q")])
        sub("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("-", nil, ""),
                     ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        sub("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return main
    }
}


// MARK: alpha.64 - PhotoLab's theme in plugin windows

extension PluginKit {
    /// A theme colour from PhotoLab, or `fallback`.
    func color(_ key: String, _ fallback: NSColor) -> NSColor {
        guard let h = theme[key] as? String else { return fallback }
        var s = h.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return fallback }
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    var isDark: Bool {
        if let d = theme["dark"] as? Bool { return d }
        if let d = theme["dark"] as? NSNumber { return d.boolValue }
        return appearance == "dark"
    }

    /// The window appearance PhotoLab's theme asks for (nil = as macOS is set).
    var nsAppearance: NSAppearance? {
        switch appearance {
        case "dark"?:
            // alpha.115 (user: text fields white in a dark theme): the system's dark appearance for windows
            // where there is one (10.14+); vibrantDark is for vibrancy views and draws text fields light.
            if #available(macOS 10.14, *) { return NSAppearance(named: .darkAqua) }
            return NSAppearance(named: .vibrantDark)
        case "light"?: return NSAppearance(named: .aqua)
        default: return nil
        }
    }

    /// The theme's appearance and scroll bars on a window and everything in it. Called for every plugin
    /// window as it becomes key or main, and again when PhotoLab's theme changes.
    static func applyTheme(to window: NSWindow) {
        if let a = PluginKit.shared.nsAppearance ?? (PluginKit.shared.appearance == "system" ? nil : window.appearance) {
            if window.appearance?.name != a.name { window.appearance = a }
        }
        if photoLabLook && PluginStyler.shouldStyle(window) { PluginStyler.style(window: window) }
        if let v = window.contentView { styleScrollers(in: v) }
    }

    /// alpha.142 (user: "consistency across plugins"): set by PluginApp.run for the plugins in PhotoLab's own look.
    static var photoLabLook = false

    /// alpha.142: PhotoLab's theme for a plugin's web page (Approved, File Router): one set of colour variables for
    /// both pages (they had their own copies), the buttons' accent and the theme's scroll bars. "" without a theme
    /// (an older PhotoLab).
    static func pageThemeCSS() -> String {
        let k = PluginKit.shared, dark = k.isDark
        if k.theme["background"] == nil { return "" }
        func hex(_ c: NSColor) -> String {
            guard let s = c.usingColorSpace(.sRGB) else { return "#000000" }
            return String(format: "#%02x%02x%02x", Int(round(s.redComponent * 255)), Int(round(s.greenComponent * 255)), Int(round(s.blueComponent * 255)))
        }
        func mix(_ a: NSColor, _ b: NSColor, _ f: CGFloat) -> String {
            guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return hex(a) }
            return hex(NSColor(srgbRed: x.redComponent + (y.redComponent - x.redComponent) * f, green: x.greenComponent + (y.greenComponent - x.greenComponent) * f,
                               blue: x.blueComponent + (y.blueComponent - x.blueComponent) * f, alpha: 1))
        }
        let bg = k.color("sidebar", dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.95, alpha: 1))
        let surface = k.color("background", dark ? NSColor(white: 0.16, alpha: 1) : .white)
        let alt = k.color("alternateRow", surface)
        let text = k.color("text", dark ? .white : .black)
        let muted = k.color("secondaryText", .gray)
        let line = k.color("separator", .gray)
        let accent = k.color("accent", NSColor(srgbRed: 0.44, green: 0.58, blue: 0.74, alpha: 1))
        let ok = NSColor(srgbRed: 0.31, green: 0.60, blue: 0.47, alpha: 1)
        let warn = k.color("warning", NSColor(srgbRed: 0.71, green: 0.54, blue: 0.24, alpha: 1))
        let bad = k.color("error", NSColor(srgbRed: 0.75, green: 0.38, blue: 0.36, alpha: 1))
        let info = NSColor(srgbRed: 0.45, green: 0.62, blue: 0.9, alpha: 1)
        let ink = dark ? mix(accent, .white, 0.35) : mix(accent, .black, 0.3)
        let field = mix(surface, text, dark ? 0.08 : 0.03)      // PhotoLab's field background (ThemeStyler), for pages that want it
        var css = "html:root{color-scheme:\(dark ? "dark" : "light");--bg:\(hex(bg));--bg2:\(mix(bg, surface, 0.5));--surface:\(hex(surface));--surface-2:\(hex(alt));"
        css += "--line:\(mix(line, surface, 0.35));--line-strong:\(hex(line));--text:\(hex(text));--text-2:\(mix(text, muted, 0.5));--muted:\(hex(muted));"
        css += "--accent:\(hex(accent));--accent-soft:\(mix(surface, accent, 0.22));--accent-softer:\(mix(surface, accent, 0.1));--accent-ink:\(ink);--accent-deep:\(mix(accent, .black, 0.2));"
        css += "--ok:\(hex(ok));--ok-soft:\(mix(surface, ok, 0.18));--warn:\(hex(warn));--warn-soft:\(mix(surface, warn, 0.18));"
        css += "--bad:\(hex(bad));--bad-soft:\(mix(surface, bad, 0.18));--info:\(hex(info));--info-soft:\(mix(surface, info, 0.18));--pl-field:\(field);}"
        // the same controls in both pages: buttons light up in the accent under the pointer (each page styles its
        // own fields with these variables already)
        css += "button:hover:not(:disabled){border-color:var(--accent)}"
        css += ".toggle{background:var(--line-strong)}"
        css += "::-webkit-scrollbar{width:12px;height:12px;background:transparent}::-webkit-scrollbar-thumb{background:var(--muted);border-radius:6px;border:3px solid transparent;background-clip:padding-box}"
        css += "::-webkit-scrollbar-corner{background:transparent}"
        return css
    }

    /// The standard scroll bars draw as thick white lines in a dark window on High Sierra; these draw
    /// in the theme's colours, like PhotoLab's own (ThemedScroller).
    static func styleScrollers(in view: NSView) {
        if let sv = view as? NSScrollView {
            if sv.hasVerticalScroller, !(sv.verticalScroller is PluginScroller) { sv.verticalScroller = PluginScroller() }
            if sv.hasHorizontalScroller, !(sv.horizontalScroller is PluginScroller) { sv.horizontalScroller = PluginScroller() }
            sv.verticalScroller?.needsDisplay = true
            sv.horizontalScroller?.needsDisplay = true
        }
        for s in view.subviews where !(s is NSTableView) && !(s is NSTextView) { styleScrollers(in: s) }
    }

    private static var observers: [NSObjectProtocol] = []

    /// alpha.67 (user: plugin windows always on top of PhotoLab's, without keeping the focus): the
    /// plugin's windows float while PhotoLab (the program that started this one) or the plugin itself is
    /// in front, and go back to the normal level when another app is - so they never cover Photoshop.
    /// alpha.115: a plugin may set its own windows' level (InstaBinder's Stay on top); nil = as below.
    static var levelFor: ((NSWindow) -> NSWindow.Level?)?
    /// alpha.163 (user): while a job runs "in the background", the plugin's windows don't float - they go behind
    /// PhotoLab's and come back to the front with a click, the Dock or Command-Tab. Back to floating afterwards.
    static var keepBehind = false {
        didSet { if keepBehind != oldValue { applyLevels() } }
    }

    static func applyLevels() {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let host = getppid(), me = ProcessInfo.processInfo.processIdentifier
        let target: NSWindow.Level = keepBehind ? .normal : ((front == host || front == me) ? .floating : .normal)
        for w in NSApp.windows where w.isVisible && w.sheetParent == nil && w.styleMask.contains(.titled)
            && (w.level == .normal || w.level == .floating) {
            let want = levelFor?(w) ?? target
            if w.level != want { w.level = want }
        }
    }

    /// Started by PluginApp: every window of the plugin gets the theme when it becomes key or main.
    static func watchWindows() {
        if !observers.isEmpty { return }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            applyLevels()
        })
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didUpdateNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { note in
                guard let w = note.object as? NSWindow else { return }
                if n == NSWindow.didUpdateNotification {
                    if w.isVisible && w.level == .normal && w.styleMask.contains(.titled) && w.sheetParent == nil { applyLevels() }
                    // cheap: only when a scroll view without our scroller has appeared
                    if let v = w.contentView, PluginKit.needsScrollers(v) { PluginKit.styleScrollers(in: v) }
                    return
                }
                PluginKit.applyTheme(to: w)
                applyLevels()
            })
        }
    }

    private static func needsScrollers(_ view: NSView) -> Bool {
        if let sv = view as? NSScrollView, (sv.hasVerticalScroller && !(sv.verticalScroller is PluginScroller)) { return true }
        for s in view.subviews where !(s is NSTableView) && !(s is NSTextView) && needsScrollers(s) { return true }
        return false
    }
}

/// A scroll bar in PhotoLab's theme colours: the track in the scroll view's own background, a soft knob.
final class PluginScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { return true }
    private var isVertical: Bool { return bounds.height >= bounds.width }

    private var trackColor: NSColor {
        var v: NSView? = superview
        while let s = v, !(s is NSScrollView) { v = s.superview }
        if let sv = v as? NSScrollView {
            if let t = sv.documentView as? NSTableView { return t.backgroundColor }
            if let t = sv.documentView as? NSTextView, t.drawsBackground { return t.backgroundColor }
            if sv.drawsBackground { return sv.backgroundColor }
        }
        return PluginKit.shared.color("background", PluginKit.shared.isDark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.97, alpha: 1))
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        trackColor.setFill()
        bounds.fill()
        PluginKit.shared.color("separator", NSColor(white: 0.5, alpha: 1)).withAlphaComponent(0.5).setFill()
        if isVertical { NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill() }
        else { NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
    }

    override func drawKnob() {
        var r = rect(for: .knob)
        r = isVertical ? r.insetBy(dx: 3.5, dy: 2) : r.insetBy(dx: 2, dy: 3.5)
        if r.width <= 0 || r.height <= 0 { return }
        let k = PluginKit.shared.color("secondaryText", PluginKit.shared.isDark ? NSColor(white: 0.75, alpha: 1) : NSColor(white: 0.35, alpha: 1))
        k.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: r, xRadius: min(r.width, r.height) / 2, yRadius: min(r.width, r.height) / 2).fill()
    }
}

// MARK: alpha.67 - PhotoLab-style dialogs in plugins (the user: Turnover QC's "Prepare for Archive" showed a
// standard macOS dialog; it should look like PhotoLab's, in PhotoLab's appearance theme).

/// Drawn as PhotoLab's own ThemedAlert: the theme's background, a coloured edge (accent; warning / error
/// colours for those styles), the plugin's icon, bold title, the default button in the accent colour.
/// Same calls as NSAlert (messageText, informativeText, alertStyle, accessoryView, addButton, runModal).
final class PluginAlert: NSObject {
    var messageText = ""
    var informativeText = ""
    var alertStyle: NSAlert.Style = .informational
    var accessoryView: NSView?
    var icon: NSImage?
    private(set) var buttons: [NSButton] = []
    let window: NSPanel

    override init() {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init()
    }

    @discardableResult
    func addButton(withTitle title: String) -> NSButton {
        let b = NSButton(title: title, target: self, action: #selector(clicked(_:)))
        b.bezelStyle = .rounded
        b.tag = 1000 + buttons.count
        if buttons.isEmpty { b.keyEquivalent = "\r" }
        let lower = title.lowercased()
        if lower == "cancel" || lower == "stop" || lower == "don\u{2019}t" || lower == "no" { b.keyEquivalent = "\u{1b}" }
        buttons.append(b)
        return b
    }

    @objc private func clicked(_ sender: NSButton) { NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: sender.tag)) }

    private final class Fill: NSView {
        var color = NSColor.windowBackgroundColor
        override func draw(_ dirtyRect: NSRect) { color.setFill(); dirtyRect.fill() }
    }

    private func build() {
        if buttons.isEmpty { addButton(withTitle: "OK") }
        let k = PluginKit.shared, dark = k.isDark
        let bg = k.color("background", dark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.97, alpha: 1))
        let text = k.color("text", dark ? NSColor(white: 0.95, alpha: 1) : .black)
        let secondary = k.color("secondaryText", dark ? NSColor(white: 0.7, alpha: 1) : NSColor(white: 0.35, alpha: 1))
        let accent = k.color("accent", NSColor(srgbRed: 0.25, green: 0.55, blue: 0.85, alpha: 1))
        let content = Fill(frame: NSRect(x: 0, y: 0, width: 460, height: 160))
        content.color = bg
        window.contentView = content
        window.appearance = k.nsAppearance ?? window.appearance
        window.backgroundColor = bg
        window.title = ""

        let edge = Fill()
        edge.color = alertStyle == .critical ? k.color("error", .systemRed) : (alertStyle == .warning ? k.color("warning", .systemOrange) : accent)
        let iv = NSImageView()
        iv.image = icon ?? NSApp.applicationIconImage
        iv.imageScaling = .scaleProportionallyUpOrDown

        let textWidth = max(360, min(620, accessoryView?.frame.width ?? 0))
        let title = NSTextField(wrappingLabelWithString: messageText)
        title.font = NSFont.boldSystemFont(ofSize: 14)
        title.textColor = text
        title.preferredMaxLayoutWidth = textWidth
        let info = NSTextField(wrappingLabelWithString: informativeText)
        info.font = NSFont.systemFont(ofSize: 12)
        info.textColor = secondary
        info.isSelectable = true
        info.preferredMaxLayoutWidth = textWidth
        info.isHidden = informativeText.isEmpty
        var views: [NSView] = [title, info]
        if let acc = accessoryView {
            if acc.frame.width > 0 { acc.widthAnchor.constraint(equalToConstant: acc.frame.width).isActive = true }
            if acc.frame.height > 0 { acc.heightAnchor.constraint(equalToConstant: acc.frame.height).isActive = true }
            views.append(acc)
        }
        let textStack = NSStackView(views: views)
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 8
        let row = NSStackView(views: Array(buttons.reversed()))
        row.orientation = .horizontal
        row.spacing = 10
        for b in buttons { b.widthAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true }
        for v in [edge, iv, textStack, row] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            edge.leadingAnchor.constraint(equalTo: content.leadingAnchor), edge.topAnchor.constraint(equalTo: content.topAnchor),
            edge.bottomAnchor.constraint(equalTo: content.bottomAnchor), edge.widthAnchor.constraint(equalToConstant: 4),
            iv.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22), iv.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            iv.widthAnchor.constraint(equalToConstant: 52), iv.heightAnchor.constraint(equalToConstant: 52),
            textStack.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 16), textStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            textStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            title.widthAnchor.constraint(equalToConstant: textWidth), info.widthAnchor.constraint(equalToConstant: textWidth),
            row.topAnchor.constraint(equalTo: textStack.bottomAnchor, constant: 20), row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: iv.trailingAnchor, constant: 16), row.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
        ])
        if let d = buttons.first {
            d.bezelColor = accent
            let lum = accent.usingColorSpace(.sRGB).map { 0.2126 * $0.redComponent + 0.7152 * $0.greenComponent + 0.0722 * $0.blueComponent } ?? 0
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            d.attributedTitle = NSAttributedString(string: d.title, attributes: [.foregroundColor: lum > 0.45 ? NSColor.black : NSColor.white,
                                                                                .font: NSFont.systemFont(ofSize: 13), .paragraphStyle: para])
        }
        content.layoutSubtreeIfNeeded()
        window.setContentSize(content.fittingSize)
        window.initialFirstResponder = buttons.first
    }

    /// Waits for a button: .alertFirstButtonReturn (1000) for the first, 1001 ...
    @discardableResult
    func runModal() -> NSApplication.ModalResponse {
        build()
        if let parent = NSApp.keyWindow ?? NSApp.mainWindow, parent !== window {
            let pf = parent.frame, f = window.frame
            window.setFrameOrigin(NSPoint(x: pf.midX - f.width / 2, y: pf.midY - f.height / 2 + pf.height / 8))
        } else {
            window.center()
        }
        window.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let r = NSApp.runModal(for: window)
        window.orderOut(nil)
        return r
    }
}


// MARK: alpha.142 (user) - plugins in PhotoLab's own look

/// PhotoLab's ThemeStyler for plugin windows: the theme's background, labels in its text / secondary colours,
/// editable fields and text views on its field background, button titles in its text colour (the default button
/// keeps macOS's blue), custom boxes in its colours; tables on the theme's background. Labels that carry a colour
/// of their own (red, green, orange: a meaning) and views with an identifier keep theirs. Web views are left to
/// their page (pageThemeCSS). Run again when PhotoLab's theme changes and each time a window comes to the front.
enum PluginStyler {
    private static let rolePrefix = "pl.role."
    private static let textColorNames: Set<String> = ["labelColor", "secondaryLabelColor", "tertiaryLabelColor", "quaternaryLabelColor",
                                                      "controlTextColor", "textColor", "disabledControlTextColor", "headerTextColor"]

    static var background: NSColor { let k = PluginKit.shared; return k.color("background", k.isDark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.97, alpha: 1)) }
    static var text: NSColor { let k = PluginKit.shared; return k.color("text", k.isDark ? NSColor(white: 0.95, alpha: 1) : .black) }
    static var secondaryText: NSColor { let k = PluginKit.shared; return k.color("secondaryText", k.isDark ? NSColor(white: 0.7, alpha: 1) : NSColor(white: 0.35, alpha: 1)) }
    static var separator: NSColor { return PluginKit.shared.color("separator", NSColor(white: 0.5, alpha: 1)) }
    static var fieldBackground: NSColor {
        return background.blended(withFraction: PluginKit.shared.isDark ? 0.08 : 0.03, of: text) ?? background
    }

    /// Plugin windows only: not macOS's own panels (Open/Save, colours, fonts) or PluginAlert (styled already).
    static func shouldStyle(_ w: NSWindow) -> Bool {
        if w is NSSavePanel || w is NSColorPanel || w is NSFontPanel { return false }
        if PluginKit.shared.theme["background"] == nil { return false }      // an older PhotoLab: as before
        return true
    }

    static func style(window w: NSWindow) {
        w.backgroundColor = background
        if let v = w.contentView { style(v) }
    }

    private static func isSystemColor(_ c: NSColor?) -> Bool {
        guard let c = c else { return true }
        return c.type == .catalog && textColorNames.contains(c.colorNameComponent)
    }

    /// A label's role, decided the first time it is seen and kept (its identifier), so a theme change recolours it right.
    static func role(_ v: NSView, _ c: NSColor?) -> String {
        if let id = v.identifier?.rawValue {
            return id.hasPrefix(rolePrefix) ? String(id.dropFirst(rolePrefix.count)) : "keep"
        }
        var r = "keep"
        if isSystemColor(c) {
            r = (c == NSColor.secondaryLabelColor || c == NSColor.tertiaryLabelColor || c == NSColor.disabledControlTextColor) ? "secondary" : "text"
        }
        v.identifier = NSUserInterfaceItemIdentifier(rolePrefix + r)
        return r
    }

    static func style(_ v: NSView) {
        if v.className.hasPrefix("WK") || v.className.hasPrefix("WebView") { return }     // the page has its own CSS
        if let tf = v as? NSTextField {
            let r = role(tf, tf.textColor)
            if r != "keep" { tf.textColor = r == "secondary" ? secondaryText : text }
            if tf.isEditable {              // as PhotoLab's own dialogs (ThemeStyler)
                tf.backgroundColor = fieldBackground
                tf.drawsBackground = true
            }
        } else if let tv = v as? NSTextView {
            if tv.identifier == nil || tv.identifier?.rawValue.hasPrefix(rolePrefix) == true {
                tv.identifier = NSUserInterfaceItemIdentifier(rolePrefix + "text")
                if tv.drawsBackground { tv.backgroundColor = fieldBackground }
                tv.insertionPointColor = text
            }
        } else if let b = v as? NSButton, !(b is NSPopUpButton) {
            if !b.title.isEmpty && b.keyEquivalent != "\r" && b.identifier == nil || b.identifier?.rawValue == rolePrefix + "button" {
                b.identifier = NSUserInterfaceItemIdentifier(rolePrefix + "button")
                let para = NSMutableParagraphStyle()
                para.alignment = b.alignment
                b.attributedTitle = NSAttributedString(string: b.title, attributes: [
                    .foregroundColor: b.isEnabled ? text : secondaryText, .font: b.font ?? NSFont.systemFont(ofSize: 13), .paragraphStyle: para])
            }
        } else if let box = v as? NSBox, box.boxType == .custom {
            box.fillColor = fieldBackground
            box.borderColor = separator
        } else if let t = v as? NSTableView {
            t.backgroundColor = background
            t.gridColor = separator.withAlphaComponent(0.5)
            if let sv = t.enclosingScrollView { sv.backgroundColor = background }
            return              // rows are made as they show: macOS's label colours follow the window's appearance
        }
        for s in v.subviews { style(s) }
    }
}
