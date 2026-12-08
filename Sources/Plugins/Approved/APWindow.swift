// APWindow.swift - Approved plugin: the window. The Approved app's own page in a WKWebView (in PhotoLab's colours),
// answering what the app's Python side answered (APBackend), its dialogs (PhotoLab's own folder chooser) and the
// Elvis login sheet.

import AppKit
import WebKit

final class APWindow: NSObject, NSWindowDelegate, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    static var shared: APWindow?
    let window: NSWindow
    private var web: WKWebView!
    private let services = APMacServices()
    private(set) var backend: APBackend!
    private var ready = false
    private var pending: [String] = []
    private var logins: [String: (DispatchSemaphore, APLocked<(String, String)?>)] = [:]
    private let lock = NSLock()
    private var themeObserver: NSObjectProtocol?

    static func show() {
        if let s = shared { s.reveal(); return }
        let w = APWindow()
        shared = w
        w.reveal()
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        services.window = self
        backend = APBackend(services: services)
        window.title = "Approved"
        window.minSize = NSSize(width: 820, height: 560)
        window.isReleasedWhenClosed = false
        if !window.setFrameUsingName("PhotoLabApproved") { window.center() }
        _ = window.setFrameAutosaveName("PhotoLabApproved")
        window.delegate = self
        applyAppearance()
        let config = WKWebViewConfiguration()
        config.userContentController.add(APWeakHandler(self), name: "fr")
        config.userContentController.addUserScript(WKUserScript(source: APWindow.themeScript(), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        themeObserver = NotificationCenter.default.addObserver(forName: PluginKit.themeChanged, object: nil, queue: .main) { [weak self] _ in
            guard let s = self else { return }
            s.applyAppearance()
            s.web.evaluateJavaScript(APWindow.themeScript(), completionHandler: nil)
        }
        web = WKWebView(frame: window.contentView!.bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        web.allowsMagnification = false
        web.uiDelegate = self
        web.navigationDelegate = self
        window.contentView!.addSubview(web)
        let ui = (Bundle.main.resourcePath ?? "") + "/ui"
        web.loadFileURL(URL(fileURLWithPath: ui + "/index.html"), allowingReadAccessTo: URL(fileURLWithPath: ui))
        addMenus()
        PluginKit.shared.log("APPROVED-1 window opened")
    }

    func reveal() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applyAppearance() {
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

    /// PhotoLab's theme as the page's colour variables (the page keeps its layout).
    static func themeCSS() -> String {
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
        let accent = k.color("accent", NSColor(srgbRed: 0.18, green: 0.77, blue: 0.71, alpha: 1))
        let ok = NSColor(srgbRed: 0.31, green: 0.60, blue: 0.47, alpha: 1)
        let warn = k.color("warning", NSColor(srgbRed: 0.71, green: 0.54, blue: 0.24, alpha: 1))
        let bad = k.color("error", NSColor(srgbRed: 0.75, green: 0.38, blue: 0.36, alpha: 1))
        let info = NSColor(srgbRed: 0.45, green: 0.62, blue: 0.9, alpha: 1)
        let ink = dark ? mix(accent, .white, 0.35) : mix(accent, .black, 0.3)
        var css = "html:root{color-scheme:\(dark ? "dark" : "light");--bg:\(hex(bg));--bg2:\(mix(bg, surface, 0.5));--surface:\(hex(surface));--surface-2:\(hex(alt));"
        css += "--line:\(mix(line, surface, 0.35));--line-strong:\(hex(line));--text:\(hex(text));--text-2:\(mix(text, muted, 0.5));--muted:\(hex(muted));"
        css += "--accent:\(hex(accent));--accent-soft:\(mix(surface, accent, 0.22));--accent-ink:\(ink);--accent-deep:\(mix(accent, .black, 0.2));"
        css += "--ok:\(hex(ok));--ok-soft:\(mix(surface, ok, 0.18));--warn:\(hex(warn));--warn-soft:\(mix(surface, warn, 0.18));"
        css += "--bad:\(hex(bad));--bad-soft:\(mix(surface, bad, 0.18));--info:\(hex(info));--info-soft:\(mix(surface, info, 0.18));}"
        css += "::-webkit-scrollbar{width:12px;height:12px;background:transparent}::-webkit-scrollbar-thumb{background:var(--muted);border-radius:6px;border:3px solid transparent;background-clip:padding-box}"
        css += "::-webkit-scrollbar-corner{background:transparent}"
        return css
    }

    static func themeScript() -> String {
        let css = themeCSS().replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return "(function(){var s=document.getElementById('pl-theme');if(!s){s=document.createElement('style');s.id='pl-theme';document.head.appendChild(s);}s.textContent='\(css)';})();"
    }

    private func addMenus() {
        guard let main = NSApp.mainMenu else { return }
        let m = NSMenu(title: "View")
        func add(_ t: String, _ k: String, _ sel: Selector) { let i = NSMenuItem(title: t, action: sel, keyEquivalent: k); i.target = self; m.addItem(i) }
        add("Approve", "1", #selector(menuWork))
        add("Audit Trail", "2", #selector(menuAudit))
        add("Settings", "3", #selector(menuSettings))
        add("Settings\u{2026}", ",", #selector(menuSettings))
        let it = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        it.submenu = m
        main.addItem(it)
    }
    @objc private func menuWork() { event("menu", "work") }
    @objc private func menuAudit() { event("menu", "audit") }
    @objc private func menuSettings() { event("menu", "settings") }

    // MARK: to the page

    private func push(_ obj: J) {
        let js = "window.HT && window.HT.receive(\(AP.jsString(AP.json(obj))));"
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            if !s.ready { s.pending.append(js); return }
            s.web.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func event(_ name: String, _ data: Any) { push(["type": "event", "name": name, "data": data]) }

    // MARK: from the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, let msg = AP.parse(text) as? J else { return }
        let mid = msg["id"] ?? NSNull()
        let args = msg["args"] as? J ?? [:]
        switch AP.str(msg["cmd"]) {
        case "ui_ready":
            ready = true
            for js in pending { web.evaluateJavaScript(js, completionHandler: nil) }
            pending.removeAll()
        case "login_answer":
            lock.lock(); let slot = logins[AP.str(args["request"])]; lock.unlock()
            if let s = slot {
                if let a = args["answer"] as? J { s.1.value = (AP.str(a["username"]), AP.str(a["password"])) }
                s.0.signal()
            }
        case "log":
            PluginKit.shared.log("W-APPROVED-9 the page reported a problem", warn: AP.str(args["level"]) == "error")
        case "backend":
            let method = AP.str(args["method"]), params = args["params"] as? J ?? [:]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let s = self else { return }
                var reply: J = ["type": "reply", "id": mid]
                do { reply["ok"] = true; reply["result"] = try s.backend.handle(method, params) } catch {
                    reply["ok"] = false
                    reply["error"] = "\(error)"
                }
                s.push(reply)
            }
        case "host":
            let command = AP.str(args["command"]), a = args["args"] as? J ?? [:]
            var reply: J = ["type": "reply", "id": mid]
            switch command {
            case "choose_files":
                let folders = AP.truthy(a["folders"])
                let picked = services.choose(["title": folders ? "Choose a Folder" : "Choose Files", "prompt": "Choose", "message": AP.str(a["prompt"]),
                                              "files": !folders, "folders": folders, "multiple": AP.truthy(a["multiple"])])
                reply["ok"] = true; reply["result"] = ["paths": picked] as J
            case "open_url":
                if let u = URL(string: AP.str(a["url"])), let sc = u.scheme?.lowercased(), ["http", "https", "mailto"].contains(sc) { _ = NSWorkspace.shared.open(u) }
                reply["ok"] = true; reply["result"] = ["ok": true] as J
            default:
                reply["ok"] = false; reply["error"] = "not available in the Approved plugin: \(command)"
            }
            push(reply)
        default:
            break
        }
    }

    // MARK: the login sheet (asked from a background thread; waits for the answer)

    func askLogin(name: String, purpose: String, user: String, message: String) -> (String, String)? {
        let rid = AP.newID("L")
        let sem = DispatchSemaphore(value: 0)
        let box = APLocked<(String, String)?>(nil)
        lock.lock(); logins[rid] = (sem, box); lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.reveal() }
        event("login_request", ["request": rid, "name": name, "purpose": purpose, "username": user, "message": message] as J)
        sem.wait()
        lock.lock(); logins.removeValue(forKey: rid); lock.unlock()
        guard let a = box.value, !a.0.isEmpty, !a.1.isEmpty else { return nil }
        return a
    }

    // MARK: closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if backend.busy {
            let a = PluginAlert()
            a.messageText = "Close Approved while it is still working?"
            a.informativeText = "The work goes on until the step in progress is finished and checked; anything not finished can be finished safely later (Approvals in this session, or the interrupted-work list at the next start)."
            a.addButton(withTitle: "Keep Working")
            a.addButton(withTitle: "Close Anyway")
            if a.runModal() != .alertSecondButtonReturn { return false }
        }
        // Saved off the main thread (PhotoLab is asked and answers meanwhile), waited for briefly.
        let sem = DispatchSemaphore(value: 0)
        let store = backend.store
        DispatchQueue.global(qos: .userInitiated).async { store.flush(); sem.signal() }
        _ = sem.wait(timeout: .now() + 5)
        return true
    }

    // MARK: page dialogs, links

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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
    }
}

/// WKUserContentController keeps its handler strongly; this breaks the cycle.
final class APWeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}
