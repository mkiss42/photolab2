// APStore.swift - Approved plugin: what it keeps. Settings (settings.json), sessions and approvals (state.json,
// replaced whole by PhotoLab: temporary name, read back, swapped in) and the audit trail (audit.jsonl, only ever
// added to) in ~/Library/Application Support/PhotoLab Approved. The Approved app kept these in SQLite; the
// plugin never opens a database for writing (PhotoLab writes its files). Its first start takes the app's settings
// (read-only) so the Elvis set-up carries over.

import Foundation

final class APStore {
    static var dir = AP.join(NSHomeDirectory(), "Library/Application Support/PhotoLab Approved")
    static var settingsPath: String { return AP.join(dir, "settings.json") }
    static var statePath: String { return AP.join(dir, "state.json") }
    static var auditPath: String { return AP.join(dir, "audit.jsonl") }
    static let appDB = AP.join(NSHomeDirectory(), "Library/Application Support/Approved/approved.sqlite")

    static let defaults: J = [
        "elvis_server": "", "elvis_login_name": "Elvis",
        "elvis_roots": [String](),
        "last_smb_dirs": J(),
        "elvis_fields": ["status": "", "approval_state": "", "approval_comment": "", "rating": "rating", "archive_reserved": "cf_archiveReserved"],
        "elvis_values": ["status": "Final", "approval_state": "Approved", "rating": 5, "archive_reserved": "True"],
        "elvis_bool_fields": [String](), "elvis_verified": NSNull(),
        "final_dir": "", "final_default": "dir", "copy_dirs": ["job": "", "drives": "", "pdfs": ""],
        "purge_days": 30, "backup_dir": "", "staging_dir": "",
        "local_roots": ["/"],
        "local_excludes": ["/System", "/Library", "/private", "/usr", "/bin", "/sbin", "/dev", "/cores", "/opt", "/Applications",
                           "/Volumes", "/net", "/home", "/var", "/etc", "/tmp", "/Network"],
        "default_types": ["psd", "psb"], "extra_types": ["pdf", "jpg", "jpeg"], "include_extra": false,
        "last_drives": [String](),
        // alpha.132: PhotoLab's Archives (Find Anything's indexes) are searched too - instant, and they cover
        // drives and shares that are slow to walk or not connected.
        "search_archives": true,
    ]

    let services: APServices
    let lock = NSRecursiveLock()
    private(set) var settings: J = APStore.defaults
    /// sessions {id: session}, assets {session id: {asset id: asset}}, txns {id: txn}, items {id: item},
    /// collections {id: collection}, kv {key: value}, order (ids in creation order).
    private var state: J = [:]
    private var dirty = false
    private var flushing = false
    var problem: String?

    init(services: APServices) { self.services = services }

    func sync<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }

    // MARK: loading

    func load() {
        if let d = try? Data(contentsOf: URL(fileURLWithPath: APStore.settingsPath)), let s = (try? JSONSerialization.jsonObject(with: d)) as? J {
            settings = APStore.merge(s)
        } else if let s = APStore.importFromApp() {
            settings = APStore.merge(s)
            services.log("APPROVED-2 settings taken over from the Approved app", warn: false)
            let keep = settings
            DispatchQueue.global(qos: .utility).async { [weak self] in _ = self?.saveSettings(keep) }   // PhotoLab is asked off the main thread
        }
        if let d = try? Data(contentsOf: URL(fileURLWithPath: APStore.statePath)), let s = (try? JSONSerialization.jsonObject(with: d)) as? J {
            state = s
        }
        for k in ["sessions", "assets", "txns", "items", "collections", "kv"] where state[k] as? J == nil { state[k] = J() }
        if state["order"] as? [String] == nil { state["order"] = [String]() }
    }

    static func merge(_ saved: J) -> J {
        var s = defaults
        for (k, v) in saved {
            if (k == "elvis_fields" || k == "elvis_values"), var base = s[k] as? J, let add = v as? J {
                for (fk, fv) in add { base[fk] = fv }
                if k == "elvis_fields" { for (fk, fv) in base { base[fk] = cleanFieldName(AP.str(fv)) } }
                s[k] = base
            } else {
                s[k] = v
            }
        }
        return s
    }

    static func cleanFieldName(_ v: String) -> String {
        return v.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{00a0}\u{200b}\u{200c}\u{200d}\u{2060}\u{feff}"))).joined()
    }

    /// The Approved app's saved settings (its kv table), read-only.
    static func importFromApp() -> J? {
        guard let out = APMacServices.sqlite(appDB, "SELECT value FROM kv WHERE key = 'settings';"),
            let s = AP.parse(AP.strip(out)) as? J else { return nil }
        return s
    }

    // MARK: settings

    @discardableResult
    func saveSettings(_ s: J) -> Bool {
        sync { settings = s }
        return services.writeShared(APStore.settingsPath, AP.json(s, pretty: true))
    }

    func setting(_ k: String) -> Any? { return sync { settings[k] } }

    // MARK: state

    func table(_ name: String) -> J { return sync { state[name] as? J ?? [:] } }

    func get(_ table: String, _ id: String) -> J? { return sync { (state[table] as? J)?[id] as? J } }

    func put(_ table: String, _ id: String, _ rec: J) {
        sync {
            var t = state[table] as? J ?? [:]
            if t[id] == nil, table != "assets" { var o = state["order"] as? [String] ?? []; o.append(id); state["order"] = o }
            t[id] = rec
            state[table] = t
            dirty = true
        }
    }

    /// Records of a table in creation order.
    func ordered(_ table: String) -> [J] {
        return sync {
            let t = state[table] as? J ?? [:]
            var out: [J] = []
            var seen = Set<String>()
            for id in state["order"] as? [String] ?? [] { if let r = t[id] as? J, seen.insert(id).inserted { out.append(r) } }
            for (id, r) in t where !seen.contains(id) { if let r = r as? J { out.append(r) } }
            return out
        }
    }

    func assets(_ sid: String) -> [String: J] {
        return sync { ((state["assets"] as? J)?[sid] as? J ?? [:]).compactMapValues { $0 as? J } }
    }

    func putAsset(_ sid: String, _ a: J) {
        sync {
            var all = state["assets"] as? J ?? [:]
            var t = all[sid] as? J ?? [:]
            t[AP.str(a["id"])] = a
            all[sid] = t
            state["assets"] = all
            dirty = true
        }
    }

    func kv(_ key: String) -> Any? { return sync { (state["kv"] as? J)?[key] } }
    func setKV(_ key: String, _ v: Any?) {
        sync {
            var t = state["kv"] as? J ?? [:]
            t[key] = v ?? NSNull()
            state["kv"] = t
            dirty = true
        }
    }

    /// Writes state.json now if anything changed (through PhotoLab: never half a file).
    @discardableResult
    func flush() -> Bool {
        lock.lock()
        if !dirty { lock.unlock(); return true }
        let text = AP.json(state)
        dirty = false
        lock.unlock()
        let ok = services.writeShared(APStore.statePath, text)
        if !ok {
            sync { dirty = true }
            problem = "PhotoLab could not save Approved's state."
            services.log("W-APPROVED-1 state.json could not be saved", warn: true)
        }
        return ok
    }

    /// Saves now and then every second while anything changes (the page's edits).
    func startAutosave() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let s = self {
                Thread.sleep(forTimeInterval: 1.0)
                s.flush()
            }
        }
    }

    // MARK: audit trail (append-only)

    func audit(_ kind: String, _ rec: J) {
        var r = rec
        r["k"] = kind
        r["ts"] = r["ts"] ?? AP.now()
        _ = services.appendShared(APStore.auditPath, AP.json(r) + "\n")
    }

    func event(_ message: String, level: String = "info", txn: String? = nil) {
        audit("event", ["level": level, "message": message, "txn_id": AP.orNull(txn)])
    }

    /// The newest `limit` records of a kind (all kinds with nil), newest first. Reads the file.
    func auditRows(_ kind: String?, limit: Int, filter: ((J) -> Bool)? = nil) -> [J] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: APStore.auditPath)), let text = String(data: d, encoding: .utf8) else { return [] }
        var out: [J] = []
        for line in text.split(separator: "\n").reversed() {
            guard let r = AP.parse(String(line)) as? J else { continue }
            if let k = kind, AP.str(r["k"]) != k { continue }
            if let f = filter, !f(r) { continue }
            out.append(r)
            if out.count >= limit { break }
        }
        return out
    }
}
