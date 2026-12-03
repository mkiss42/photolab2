// BDWindow.swift - BinderDrop plugin: its window. BinderDrop's own page (ui.html, unchanged) is served
// from inside the plugin (binderdrop://app/); the page's /api/ calls come here through a small fetch
// bridge and are answered by the engine, as BinderDrop's local server answered them. Closing the window
// keeps BinderDrop watching (while PhotoLab is open); the page's Quit stops it.

import AppKit
import WebKit

final class BDSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var core: BDCore?
    private var stopped = Set<ObjectIdentifier>()
    private let lock = NSLock()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url
        let path = url?.path ?? "/"
        let query = url?.query ?? ""
        let id = ObjectIdentifier(task)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let s = self else { return }
            let (data, type) = s.respond(path, query)
            DispatchQueue.main.async {
                s.lock.lock(); let gone = s.stopped.remove(id) != nil; s.lock.unlock()
                if gone { return }
                let resp = HTTPURLResponse(url: url ?? URL(string: "binderdrop://app/")!, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": type, "Cache-Control": query.contains("v=") ? "max-age=31536000" : "no-store"])!
                task.didReceive(resp)
                task.didReceive(data ?? Data())
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        lock.lock(); stopped.insert(ObjectIdentifier(task)); lock.unlock()
    }

    private func respond(_ path: String, _ query: String) -> (Data?, String) {
        let res = Bundle.main.resourcePath ?? ""
        if path == "/" || path == "/index.html" {
            return (FileManager.default.contents(atPath: BD.join(res, "ui/ui.html")), "text/html; charset=utf-8")
        }
        guard let core = core else { return (nil, "text/plain") }
        if path.hasPrefix("/thumb/") { return thumb(core, String(path.dropFirst(7)), query) }
        if path.hasPrefix("/photo/") { return photo(core, String(path.dropFirst(7)), query) }
        return (nil, "text/plain")
    }

    private func thumb(_ core: BDCore, _ id: String, _ q: String) -> (Data?, String) {
        let t = core.thing(id)
        // 1.5.0 Instant Binder: the page as it will look, drawn here (InDesign has not made it yet)
        if let o = t, o.b("instant_page"), o.s("pdf").isEmpty {
            if let d = BDThumbs.shared.cached("i:\(id):\(q)", { BDThumbs.pagePreview(core, o) }) { return (d, "image/png") }
        }
        if let o = t {
            let key = "t:\(id):\(q):\(o.s("pdf"))"
            if let d = BDThumbs.shared.cached(key, {
                if !o.s("pdf").isEmpty && core.env.exists(o.s("pdf")), let cg = BDThumbs.pdfPage(o.s("pdf"), max: 600) { return BDThumbs.png(cg) }
                if !o.s("source").isEmpty, core.env.exists(o.s("source")), let cg = BDThumbs.image(o.s("source"), max: 600) { return BDThumbs.png(cg) }
                return nil
            }) { return (d, "image/png") }
        }
        if let g = core.findGroup(id) { return (BDSchemeHandler.groupSVG(g), "image/svg+xml") }
        if t == nil {
            // alpha.70: a page added in InDesign has its own PDF once the binder came back from editing
            for b in core.st.binders {
                let pdf = core.pagePDF(b, id)
                if !pdf.isEmpty && core.env.exists(pdf),
                    let d = BDThumbs.shared.cached("t:\(id):\(q):\(pdf)", { BDThumbs.pdfPage(pdf, max: 600).flatMap { BDThumbs.png($0) } }) {
                    return (d, "image/png")
                }
            }
            return (BDSchemeHandler.placeholder("Added in InDesign", ""), "image/svg+xml")
        }
        return (BDSchemeHandler.placeholder("", t?.s("orientation") ?? ""), "image/svg+xml")
    }

    private func photo(_ core: BDCore, _ id: String, _ q: String) -> (Data?, String) {
        guard let r = core.find(id), core.env.exists(r.s("source")) else { return (BDSchemeHandler.placeholder("", "horizontal"), "image/svg+xml") }
        if let d = BDThumbs.shared.cached("p:\(id):\(q)", { BDThumbs.image(r.s("source"), max: 500).flatMap { BDThumbs.jpeg($0) } }) {
            return (d, "image/jpeg")
        }
        return (BDSchemeHandler.placeholder("", r.s("orientation")), "image/svg+xml")
    }

    static func placeholder(_ label: String, _ orient: String) -> Data {
        var photo = orient == "vertical" ? "<rect x=\"36\" y=\"70\" width=\"747\" height=\"499\" fill=\"#c9d5e1\"/>"
                                         : "<rect x=\"9\" y=\"48\" width=\"774\" height=\"516\" fill=\"#c9d5e1\"/>"
        if !label.isEmpty { photo = "<rect x=\"0\" y=\"0\" width=\"792\" height=\"612\" fill=\"#e8eef4\"/>" }
        let txt = label.isEmpty ? "" : "<text x=\"396\" y=\"320\" font-family=\"Helvetica, Arial\" font-size=\"44\" fill=\"#41566e\" text-anchor=\"middle\">\(label)</text>"
        return ("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 792 612\"><rect width=\"792\" height=\"612\" fill=\"#f4f7fa\"/>\(photo)\(txt)</svg>").data(using: .utf8)!
    }

    static func groupSVG(_ g: D) -> Data {
        var s = "<rect width=\"792\" height=\"612\" fill=\"#f4f7fa\"/>"
        let (x0, y0, W, H, gt) = (9.0, 48.0, 774.0, 516.0, 9.0)
        let cw = (W - gt) / 2, ch = (H - gt) / 2
        let boxes: [(Double, Double, Double, Double)]
        if g.s("layout") == "4up" {
            boxes = [(x0, y0, cw, ch), (x0 + cw + gt, y0, cw, ch), (x0, y0 + ch + gt, cw, ch), (x0 + cw + gt, y0 + ch + gt, cw, ch)]
        } else if g.s("side") == "right" {
            boxes = [(x0 + cw + gt, y0, cw, H), (x0, y0, cw, ch), (x0, y0 + ch + gt, cw, ch)]
        } else {
            boxes = [(x0, y0, cw, H), (x0 + cw + gt, y0, cw, ch), (x0 + cw + gt, y0 + ch + gt, cw, ch)]
        }
        let slots = g.strings("slots")
        for (i, b) in boxes.enumerated() {
            let filled = i < slots.count && !slots[i].isEmpty
            s += String(format: "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"%@\"/>", b.0, b.1, b.2, b.3, filled ? "#9fb7cc" : "#e1e8ef")
        }
        s += "<rect x=\"216\" y=\"576\" width=\"360\" height=\"10\" fill=\"#43566e\"/>"
        return ("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 792 612\">\(s)</svg>").data(using: .utf8)!
    }
}

final class BDWindow: NSObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate, NSWindowDelegate {
    static var shared: BDWindow?

    let window: NSWindow
    private var web: WKWebView!
    let env: BDMacEnv
    let core: BDCore
    private let scheme = BDSchemeHandler()

    /// The page's fetch("/api/...") goes to the window instead of a server.
    static let fetchBridge = """
    (function () {
      var orig = window.fetch, seq = 0, waiting = {};
      window.__bdReply = function (id, text) { var w = waiting[id]; delete waiting[id]; if (w) w(text); };
      window.fetch = function (url, opts) {
        var u = String(url).replace(/^binderdrop:\\/\\/app/, "");
        if (u.indexOf("/api/") !== 0) return orig.apply(this, arguments);
        var path = u.split("?")[0], body = (opts && opts.body) ? String(opts.body) : "{}";
        return new Promise(function (resolve) {
          var id = ++seq;
          waiting[id] = function (t) {
            resolve({ ok: true, status: 200, json: function () { return Promise.resolve(JSON.parse(t)); },
                      text: function () { return Promise.resolve(t); } });
          };
          window.webkit.messageHandlers.bd.postMessage(JSON.stringify({ cmd: "api", id: id, path: path, body: body }));
        });
      };
    })();
    """

    static func show() {
        if let s = shared { s.reveal(); return }
        let w = BDWindow()
        shared = w
        w.reveal()
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 860),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        let e = BDMacEnv()
        env = e
        core = BDCore(env: e)
        super.init()
        env.window = self
        env.settings = { [weak self] in self?.core.st.settingsCopy() ?? [:] }
        core.templatePath = BD.join(env.resources, "StillsPhotoPage_base.idml")
        core.start()
        scheme.core = core
        window.title = "BinderDrop"
        window.minSize = NSSize(width: 900, height: 620)
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(calibratedRed: 14 / 255, green: 26 / 255, blue: 43 / 255, alpha: 1)
        if #available(macOS 10.14, *) { window.appearance = NSAppearance(named: .darkAqua) }
        if !window.setFrameUsingName("PhotoLabBinderDrop") { window.center() }
        _ = window.setFrameAutosaveName("PhotoLabBinderDrop")
        window.delegate = self
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: "binderdrop")
        config.userContentController.addUserScript(WKUserScript(source: BDWindow.fetchBridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(BDWeakHandler(self), name: "bd")
        let wv = BDWebView(frame: window.contentView!.bounds, configuration: config)
        wv.owner = self
        wv.registerForDraggedTypes([NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType"), NSPasteboard.PasteboardType(rawValue: "public.file-url")])
        web = wv
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        web.uiDelegate = self
        web.navigationDelegate = self
        window.contentView!.addSubview(web)
        web.load(URLRequest(url: URL(string: "binderdrop://app/")!))
        PluginKit.shared.log("BDROP-1 BinderDrop window opened")
    }

    // MARK: alpha.64 - the drop zone

    func dragHighlight(_ on: Bool) { web.evaluateJavaScript("window.bdDrag&&bdDrag(\(on))", completionHandler: nil) }

    private func tellPage(_ r: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: r, options: []), let s = String(data: d, encoding: .utf8) else { return }
        DispatchQueue.main.async { self.web.evaluateJavaScript("window.bdDropped&&bdDropped(\(s))", completionHandler: nil) }
    }

    /// Dropped files (and the files in dropped folders) are copied into the watch folder by PhotoLab; the
    /// watcher then builds their pages as for any new photo. The originals are not touched.
    func dropped(_ paths: [String]) {
        let watch = core.st.set("watch_folder"), watching = core.st.watching
        tellPage(["dropping": paths.count])      // alpha.75: the page shows a spinner at once
        if core.instantOn {
            // 1.5.0 Instant Binder: the photos are used where they are (nothing copied)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let s = self else { return }
                let r = s.core.instantAdd(paths)
                PluginKit.shared.log("I-BDROP-3 drop zone: \(BD.int(r["added"]) ?? 0) photo(s) added to the Instant Binder")
                s.tellPage(["instant_added": BD.int(r["added"]) ?? 0, "skipped": BD.int(r["skipped"]) ?? 0])
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let s = self else { return }
            guard BD.isDir(watch) else { s.tellPage(["error": "Choose a watch folder in Settings first."]); return }
            let fm = FileManager.default
            var files: [String] = []
            for p in paths {
                if BD.isDir(p) {
                    for n in ((try? fm.contentsOfDirectory(atPath: p)) ?? []).sorted() where !n.hasPrefix(".") {
                        let f = BD.join(p, n)
                        if !BD.isDir(f) { files.append(f) }
                    }
                } else if !BD.base(p).hasPrefix(".") { files.append(p) }
            }
            // Already in the watch folder: nothing to copy.
            let inWatch = files.filter { BD.dir($0) == watch }
            files = files.filter { BD.dir($0) != watch }
            if files.isEmpty { s.tellPage(["error": inWatch.isEmpty ? "Nothing to copy in what was dropped." : "Those are already in the watch folder."]); return }
            s.tellPage(["busy": files.count])
            let r = PluginKit.shared.callAndWait("host.files.copy", ["sources": files, "into": watch, "conflict": "keepBoth"], timeout: 3600)
            guard let res = r.result else { s.tellPage(["error": "PhotoLab could not copy them: " + (r.message ?? "no answer")]); return }
            let failed = (res["failed"] as? [Any])?.count ?? 0, done = (res["done"] as? [Any])?.count ?? 0
            PluginKit.shared.log("I-BDROP-2 drop zone: \(done) file(s) copied into the watch folder, \(failed) failed")
            if failed > 0 { s.tellPage(["error": "\(failed) of \(files.count) could not be copied into the watch folder (\(done) were); nothing else was changed."]); return }
            s.tellPage(["copied": done, "skipped": inWatch.count, "watching": watching])
        }
    }

    func reveal() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Messages from the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, let msg = BD.parse(text) as? J else { return }
        switch BD.str(msg["cmd"]) {
        case "api":
            let id = msg["id"] ?? NSNull(), path = BD.str(msg["path"])
            let body = BD.parse(BD.str(msg["body"])) as? J ?? [:]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let s = self else { return }
                let res = s.core.api(path, body) ?? ["error": "not found"]
                let js = "window.__bdReply(\(BD.json([id]).dropFirst().dropLast()), \(BD.jsString(BD.json(res))));"
                DispatchQueue.main.async { s.web.evaluateJavaScript(js, completionHandler: nil) }
            }
        case "choose":
            let path = choose(BD.str(msg["kind"]), BD.str(msg["prompt"]))
            web.evaluateJavaScript("window.BD_reply && window.BD_reply(\(BD.json([msg["id"] ?? NSNull()]).dropFirst().dropLast()), \(BD.jsString(path)));", completionHandler: nil)
        case "quit_done":
            NSApp.terminate(nil)
        default:
            break
        }
    }

    private func choose(_ kind: String, _ prompt: String) -> String {
        // alpha.60: PhotoLab's own chooser, never the system's open panel.
        var o: [String: Any] = ["title": kind == "folder" ? "Choose a Folder" : "Choose a File", "prompt": "Choose", "message": prompt]
        if kind != "folder" {
            o["files"] = true
            if kind == "app" { o["types"] = ["app"]; o["start"] = "/Applications" }
            else if kind == "joboptions" { o["types"] = ["joboptions"] }
        }
        return PluginKit.shared.choose(o).first ?? ""
    }

    // MARK: Closing keeps BinderDrop watching

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window.orderOut(nil)
        return false
    }

    // MARK: Page dialogs; the page never navigates away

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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let sc = navigationAction.request.url?.scheme?.lowercased() ?? ""
        if sc == "binderdrop" || sc == "about" { decisionHandler(.allow); return }
        if let u = navigationAction.request.url, ["http", "https", "mailto"].contains(sc) { _ = NSWorkspace.shared.open(u) }
        decisionHandler(.cancel)
    }
}

final class BDWeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}


/// alpha.64: the window takes file drops (BinderDrop's drop zone) - a copy goes into the watch folder.
final class BDWebView: WKWebView {
    weak var owner: BDWindow?

    private func paths(_ s: NSDraggingInfo) -> [String] {
        let pb = s.draggingPasteboard
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls.map { $0.path } }
        return pb.propertyList(forType: NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType")) as? [String] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if paths(sender).isEmpty { return super.draggingEntered(sender) }
        owner?.dragHighlight(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if paths(sender).isEmpty { return super.draggingUpdated(sender) }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        owner?.dragHighlight(false)
        if let s = sender, paths(s).isEmpty { super.draggingExited(sender) }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = paths(sender)
        if p.isEmpty { return super.performDragOperation(sender) }
        owner?.dropped(p)
        return true
    }
}
