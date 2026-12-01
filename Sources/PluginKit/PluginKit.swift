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
    static func run(name: String, version: String, onRun: @escaping ([String: Any]) -> Void, selfTest: (() -> Int32)? = nil,
                    keepRunningWithoutWindows: Bool = false) -> Never {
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
        case "dark"?: return NSAppearance(named: .vibrantDark)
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
        if let v = window.contentView { styleScrollers(in: v) }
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

    /// Started by PluginApp: every window of the plugin gets the theme when it becomes key or main.
    static func watchWindows() {
        if !observers.isEmpty { return }
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didUpdateNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { note in
                guard let w = note.object as? NSWindow else { return }
                if n == NSWindow.didUpdateNotification {
                    // cheap: only when a scroll view without our scroller has appeared
                    if let v = w.contentView, PluginKit.needsScrollers(v) { PluginKit.styleScrollers(in: v) }
                    return
                }
                PluginKit.applyTheme(to: w)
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
