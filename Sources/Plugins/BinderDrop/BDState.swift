// BDState.swift - BinderDrop plugin: settings and state, in the same files as the BinderDrop app
// (~/Library/Application Support/BinderDrop/settings.json and state.json), so settings, the page list and
// binders carry over. Saved through PhotoLab (host.sharedText.write): plugins never write files.

import Foundation

/// What BinderDrop's engine needs from around it (PhotoLab, InDesign, the Mac); a stand-in in the self-test.
protocol BDEnv: AnyObject {
    /// One InDesign job (ExtendScript), its result. Throws BDError (code "BUSY" when the binder is open there).
    func indesign(_ job: J, timeout: Double) throws -> J
    func exists(_ path: String) -> Bool
    /// Moves a file into `folder` (made if missing) as `name` (a free name if taken). Returns where it went, or nil.
    func moveTo(_ path: String, folder: String, name: String) -> String?
    /// Copies a file into `folder` (made if missing). Returns the copy's path, or nil.
    func copyInto(_ path: String, folder: String) -> String?
    func makeFolders(_ paths: [String])
    func writeShared(_ path: String, _ text: String) -> Bool
    func notify(_ title: String, _ text: String)
    func log(_ text: String, warn: Bool)
    /// Pages changed: thumbnails of these ids are out of date.
    func thumbsChanged(_ ids: [String])
    func indesignForward()
    /// alpha.70: PhotoLab puts these PDFs together, in this order, as a new file `name` in `folder`.
    /// (the file made, or nil and why)
    func combinePDFs(_ files: [String], folder: String, name: String) -> (String?, String?)
    /// alpha.64: is InDesign running (asked without starting it)?
    func indesignRunning() -> Bool
    /// alpha.64: the names in a folder (to see InDesign's .idlk lock files).
    func listNames(_ dir: String) -> [String]
    func open(_ path: String)
    func reveal(_ path: String)
    /// The page's Quit: stop watching and end the plugin.
    func quit()
}

struct BDError: Error, CustomStringConvertible {
    let message: String
    let code: String
    init(_ m: String, _ code: String = "") { message = m; self.code = code }
    var description: String { return message }
}

enum BDState {
    static let version = "1.4.5"            // the page checks it against its own (UI_VERSION)
    static var support = BD.join(NSHomeDirectory(), "Library/Application Support/BinderDrop")
    static var settingsPath: String { return BD.join(support, "settings.json") }
    static var statePath: String { return BD.join(support, "state.json") }
    static let prev = "z_Previous Versions"

    static let layout: J = ["hFrameWidth": 774, "edgeMin": 9, "captionDepth": 36, "hCenterShift": 0,
                            "vCenterShift": 13.5, "vCaptionLength": 567, "gutter": 9]

    static let defaultSettings: J = [
        "watch_folder": "", "output_folder": "", "preset": "", "mode": "binder",
        "extensions": "jpg, jpeg, tif, tiff, png, psd", "include_subfolders": false, "copy_links": false,
        "make_idml": false, "exclude_on": false, "exclude_terms": "", "replace_on": false, "replace_terms": "",
        "caption_mode": "filename", "caption_before": "", "caption_keep_after": false, "caption_after": "",
        "caption_keep_ext": true, "notify": true, "indesign_app": "", "poll_seconds": 2, "settle_seconds": 5,
        "close_combine": "ask", "after_close": "new", "thumb_size": 200, "page_layout": "single",
    ]

    static let recDefaults: J = ["stem": "", "caption": "", "caption_note": "", "sig": NSNull(), "hash": "", "rev": 0, "pdf": "",
                                 "indd": "", "idml": "", "error": "", "note": "", "orientation": "", "binder": "",
                                 "binder_pending": "", "hidden": false, "versions": [Any](), "updated": "",
                                 "made_sig": NSNull(), "group": ""]

    static let groupDefaults: J = ["layout": "4up", "side": "left", "members": [Any](), "slots": [Any](), "auto": true,
                                   "filling": false, "binder": "", "base": "", "rev": 0, "pdf": "", "indd": "", "idml": "",
                                   "status": "queued", "error": "", "note": "", "caption": "", "binder_pending": "",
                                   "anchor": "", "remove": [Any](), "versions": [Any](), "added": "", "updated": "", "gone": false]

    static let capacity = ["4up": 4, "3up": 3]

    /// Reads a file (the self-test reads from memory instead).
    static var readData: (String) -> Data? = { FileManager.default.contents(atPath: $0) }

    static func read(_ path: String) -> J? {
        guard let d = readData(path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d, options: [])) as? J
    }
}

/// STATE of the app: every field behind D.lock.
final class BDStore {
    private var s: J = ["watching": false, "baseline": J(), "presets": [Any](), "indesign_version": "", "seen": J(),
                        "current_binder": "", "sequence": [Any](), "filling": ""]
    private var _records: [D] = [], _binders: [D] = [], _groups: [D] = [], _combines: [D] = []
    var settings: J = BDState.defaultSettings
    private func locked<T>(_ f: () -> T) -> T { D.lock.lock(); defer { D.lock.unlock() }; return f() }

    var records: [D] { return locked { _records } }
    var binders: [D] { return locked { _binders } }
    var groups: [D] { return locked { _groups } }
    var combines: [D] { return locked { _combines } }
    func addRecord(_ d: D) { locked { _records.append(d) } }
    func addBinder(_ d: D) { locked { _binders.append(d) } }
    func addGroup(_ d: D) { locked { _groups.append(d) } }
    func addCombine(_ d: D) { locked { _combines.append(d) } }
    func setCombines(_ c: [D]) { locked { _combines = c } }
    func clearAll() { locked { _records = []; _binders = []; _groups = []; _combines = [] } }

    subscript(_ k: String) -> Any? {
        get { return locked { s[k] } }
        set { locked { s[k] = newValue } }
    }
    var watching: Bool { get { return BD.truthy(self["watching"]) } set { self["watching"] = newValue } }
    var currentBinder: String { get { return BD.str(self["current_binder"]) } set { self["current_binder"] = newValue } }
    var filling: String { get { return BD.str(self["filling"]) } set { self["filling"] = newValue } }
    var sequence: [String] { get { return (self["sequence"] as? [Any] ?? []).map { BD.str($0) } } set { self["sequence"] = newValue } }
    func set(_ k: String) -> String { return BD.str(locked { settings[k] }) }
    func on(_ k: String) -> Bool { return BD.truthy(locked { settings[k] }) }

    /// Reads settings.json and state.json as the app does. Returns work to queue: ("make", id) / ("pending", id).
    func load() -> [(String, String)] {
        var todo: [(String, String)] = []
        if let st = BDState.read(BDState.settingsPath) { for (k, v) in st { settings[k] = v } }
        if settings["mode"] == nil { settings["mode"] = "binder" }
        let raw = BDState.read(BDState.statePath) ?? [:]
        for (k, v) in raw where !["records", "binders", "groups", "combines"].contains(k) { s[k] = v }
        for k in ["sequence"] where s[k] == nil { s[k] = [Any]() }
        if s["current_binder"] == nil { s["current_binder"] = "" }
        if s["filling"] == nil { s["filling"] = "" }
        _groups = (raw["groups"] as? [J] ?? []).map { g in
            var x = g
            for (k, v) in BDState.groupDefaults where x[k] == nil { x[k] = v }
            return D(x)
        }
        _records = (raw["records"] as? [J] ?? []).map { r in
            var x = r
            for (k, v) in BDState.recDefaults where x[k] == nil { x[k] = v }
            if BD.str(x["stem"]).isEmpty {
                x["stem"] = BD.splitext(BD.base(BD.str(x["pdf"]).isEmpty ? BD.str(x["name"]) : BD.str(x["pdf"]))).0
            }
            if x["sig"] is NSNull, let size = x["size"], !(size is NSNull) { x["sig"] = [size, x["mtime"] ?? NSNull()] }
            let st = BD.str(x["status"])
            if st == "queued" || st == "working" { x["status"] = "queued"; todo.append(("make", BD.str(x["id"]))) }
            return D(x)
        }
        _binders = (raw["binders"] as? [J] ?? []).map { D($0) }
        for b in _binders where b.b("pending_work") { todo.append(("pending", b.s("id"))) }
        _combines = (raw["combines"] as? [J] ?? []).map { D($0) }
        return todo
    }

    func stateJSON() -> J {
        return locked {
            var out = s
            out["records"] = _records.map { $0.v }
            out["binders"] = _binders.map { $0.v }
            out["groups"] = _groups.map { $0.v }
            out["combines"] = _combines.map { $0.v }
            return out
        }
    }

    func settingsCopy() -> J { return locked { settings } }
    func setSetting(_ k: String, _ v: Any) { locked { settings[k] = v } }
}
