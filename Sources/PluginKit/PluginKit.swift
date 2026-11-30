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
                reply(id, ["name": name, "version": version, "protocol": PluginProtocol.version,
                           "capabilities": [["id": "window", "title": name]]])
            case "run":
                if let a = params["appearance"] as? String { appearance = a }
                let inputs = params["inputs"] as? [String: Any] ?? [:]
                DispatchQueue.main.async { [weak self] in
                    NSApp.activate(ignoringOtherApps: true)
                    self?.onRun?(inputs)
                }
                reply(id, ["ok": true])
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
