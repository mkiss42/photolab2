// APHost.swift - Approved plugin: everything it asks of PhotoLab and the Mac. Every change to a file is a
// PhotoLab request (host.*): the plugin itself only reads. The self-test puts a stand-in in its place.

import AppKit
import Security

protocol APServices: AnyObject {
    var hostProtocol: Int { get }
    func writeShared(_ path: String, _ text: String) -> Bool
    func appendShared(_ path: String, _ text: String) -> Bool
    func metaRead(_ files: [String]) -> [String: J]
    func metaWrite(_ items: [J]) -> J
    func renameFile(_ path: String, _ name: String) throws -> String
    func copy(_ sources: [String], into: String, conflict: String, progress: ((Int64, Int64) -> Void)?, cancelled: @escaping () -> Bool) -> J
    func moveTo(_ path: String, folder: String, name: String) throws -> String
    func makeFolders(_ paths: [String]) throws
    func trash(_ paths: [String]) -> J
    func download(_ url: URL, headers: [String: String], folder: String, name: String, size: Int64?,
                  progress: ((Int64, Int64) -> Void)?, cancelled: @escaping () -> Bool) throws -> String
    func find(_ roots: [String], contains: String, types: [String], skip: [String], skipNames: [String],
              progress: ((Int, Int) -> Void)?, cancelled: @escaping () -> Bool) -> J
    func archivesFind(_ text: String, types: [String]) -> J
    func picture(_ path: String, maxPixels: Int) -> Data?
    func reveal(_ path: String, open: Bool)
    func foldersChanged(_ folders: [String])
    func log(_ text: String, warn: Bool)
    func credential(name: String, purpose: String, reenter: Bool, message: String?) throws -> (String, String)
    func loginStatus(_ name: String) -> J
    func loginSave(_ name: String, user: String, password: String?) throws
    func openFile(_ path: String, photoshop: Bool, preview: Bool) throws
    func choose(_ options: J) -> [String]
    func copyText(_ text: String) -> Bool
}

final class APMacServices: APServices {
    let kit = PluginKit.shared
    weak var window: APWindow?
    var hostProtocol: Int { return kit.hostProtocol }

    private func call(_ method: String, _ params: J, timeout: Double = 600, progress: ((J) -> Void)? = nil,
                      cancelled: (() -> Bool)? = nil) -> PluginReply {
        guard let cancelled = cancelled else { return kit.callAndWait(method, params, timeout: timeout, progress: progress) }
        let sem = DispatchSemaphore(value: 0)
        var out: PluginReply = .failure(code: PluginProtocol.Code.timeout, message: "PhotoLab did not answer in time")
        let id = kit.call(method, params, progress: progress) { r in out = r; sem.signal() }
        let until = Date().addingTimeInterval(timeout)
        var stopped = false
        while sem.wait(timeout: .now() + 0.4) == .timedOut {
            if !stopped && cancelled() { kit.cancel(id); stopped = true }
            if Date() > until { kit.cancel(id); break }
        }
        return out
    }

    private func result(_ r: PluginReply) throws -> J {
        switch r {
        case .ok(let j): return j
        case .failure(_, let m): throw APError(m)
        }
    }

    func writeShared(_ path: String, _ text: String) -> Bool {
        return call("host.sharedText.write", ["path": path, "text": text], timeout: 60).result != nil
    }
    func appendShared(_ path: String, _ text: String) -> Bool {
        return call("host.sharedText.append", ["path": path, "text": text], timeout: 60).result != nil
    }
    func metaRead(_ files: [String]) -> [String: J] {
        guard !files.isEmpty else { return [:] }
        return call("host.meta.read", ["files": files], timeout: 120 + Double(files.count)).result?["records"] as? [String: J] ?? [:]
    }
    func metaWrite(_ items: [J]) -> J {
        switch call("host.meta.write", ["items": items], timeout: 3600) {
        case .ok(let j): return j
        case .failure(_, let m): return ["error": m]
        }
    }
    func renameFile(_ path: String, _ name: String) throws -> String {
        return AP.str(try result(call("host.files.rename", ["path": path, "name": name], timeout: 300))["path"])
    }
    func copy(_ sources: [String], into: String, conflict: String, progress: ((Int64, Int64) -> Void)?, cancelled: @escaping () -> Bool) -> J {
        let r = call("host.files.copy", ["sources": sources, "into": into, "conflict": conflict], timeout: 24 * 3600,
                     progress: { p in progress?(AP.i64(p["bytes"]) ?? 0, AP.i64(p["total"]) ?? 0) }, cancelled: cancelled)
        switch r {
        case .ok(let j): return j
        case .failure(_, let m): return ["error": m, "failed": sources.map { ["path": $0, "why": m] }]
        }
    }
    func moveTo(_ path: String, folder: String, name: String) throws -> String {
        return AP.str(try result(call("host.files.moveTo", ["path": path, "folder": folder, "name": name], timeout: 24 * 3600))["path"])
    }
    func makeFolders(_ paths: [String]) throws { _ = try result(call("host.files.makeFolders", ["paths": paths], timeout: 120)) }
    func trash(_ paths: [String]) -> J {
        switch call("host.files.trash", ["paths": paths], timeout: 600) {
        case .ok(let j): return j
        case .failure(_, let m): return ["done": [String](), "failed": paths.map { ["path": $0, "why": m] }]
        }
    }
    func download(_ url: URL, headers: [String: String], folder: String, name: String, size: Int64?,
                  progress: ((Int64, Int64) -> Void)?, cancelled: @escaping () -> Bool) throws -> String {
        var p: J = ["url": url.absoluteString, "headers": headers, "folder": folder, "name": name]
        if let s = size { p["size"] = NSNumber(value: s) }
        let r = call("host.files.download", p, timeout: 24 * 3600, progress: { j in progress?(AP.i64(j["bytes"]) ?? 0, AP.i64(j["total"]) ?? 0) },
                     cancelled: cancelled)
        return AP.str(try result(r)["path"])
    }
    func find(_ roots: [String], contains: String, types: [String], skip: [String], skipNames: [String],
              progress: ((Int, Int) -> Void)?, cancelled: @escaping () -> Bool) -> J {
        let r = call("host.files.find", ["roots": roots, "contains": contains, "types": types, "skip": skip, "skipNames": skipNames, "limit": 5000],
                     timeout: 6 * 3600, progress: { j in progress?(AP.int(j["scanned"]) ?? 0, AP.int(j["found"]) ?? 0) }, cancelled: cancelled)
        switch r {
        case .ok(let j): return j
        case .failure(_, let m): return ["error": m]
        }
    }
    func archivesFind(_ text: String, types: [String]) -> J {
        switch call("host.archives.find", ["text": text, "types": types], timeout: 60) {
        case .ok(let j): return j
        case .failure(_, let m): return ["error": m]
        }
    }
    func picture(_ path: String, maxPixels: Int) -> Data? {
        guard let r = call("host.picture", ["path": path, "maxPixels": maxPixels], timeout: 60).result, let b = r["jpeg"] as? String else { return nil }
        return Data(base64Encoded: b)
    }
    func reveal(_ path: String, open: Bool) { kit.reveal(path, open: open) }
    func foldersChanged(_ folders: [String]) { if !folders.isEmpty { kit.foldersChanged(Array(Set(folders))) } }
    func log(_ text: String, warn: Bool) { kit.log(AP.ascii(text), warn: warn) }
    func choose(_ options: J) -> [String] { return kit.choose(options) }
    func copyText(_ text: String) -> Bool {
        var ok = false
        let work = { NSPasteboard.general.clearContents(); ok = NSPasteboard.general.setString(text, forType: .string) }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        return ok
    }

    func openFile(_ path: String, photoshop: Bool, preview: Bool) throws {
        var args: [String] = []
        if photoshop, let ps = APMacServices.photoshop() { args = ["-a", ps] }
        else if preview { args = ["-a", "Preview"] }
        let p = Process()
        p.launchPath = "/usr/bin/open"
        p.arguments = args + [path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.launch()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw APError("The file could not be opened.") }
    }

    /// The newest Photoshop in /Applications.
    static func photoshop() -> String? {
        if let p = NSWorkspace.shared.absolutePathForApplication(withBundleIdentifier: "com.adobe.Photoshop") { return p }
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        for d in apps.filter({ $0.hasPrefix("Adobe Photoshop") }).sorted().reversed() {
            let inner = AP.join("/Applications", d)
            if d.hasSuffix(".app") { return inner }
            if let a = ((try? FileManager.default.contentsOfDirectory(atPath: inner)) ?? []).first(where: { $0.hasPrefix("Adobe Photoshop") && $0.hasSuffix(".app") }) {
                return AP.join(inner, a)
            }
        }
        return nil
    }

    // MARK: Elvis login (the Keychain; shared with the Approved app and HomeTools, as the app does)

    static let ownService = "Approved"
    static let htService = "HomeTools"
    static let htDB = AP.join(NSHomeDirectory(), "Library/Application Support/HomeTools/db/hometools.sqlite")
    private let loginLock = NSLock()

    static func secretGet(_ service: String, _ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var res: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &res) == errSecSuccess, let d = res as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func secretSet(_ service: String, _ account: String, _ secret: String, _ label: String) -> Bool {
        let data = secret.data(using: .utf8) ?? Data()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        var st = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if st == errSecItemNotFound {
            var a = q
            a[kSecValueData as String] = data
            a[kSecAttrLabel as String] = label
            st = SecItemAdd(a as CFDictionary, nil)
        }
        return st == errSecSuccess
    }

    /// A read-only query with macOS's own sqlite3 (HomeTools' logins, the Approved app's settings).
    static func sqlite(_ db: String, _ sql: String) -> String? {
        guard FileManager.default.fileExists(atPath: db) else { return nil }
        let p = Process()
        p.launchPath = "/usr/bin/sqlite3"
        p.arguments = ["-readonly", db, sql]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.launch()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func htLogin(_ name: String) -> (id: String, user: String)? {
        let sql = "SELECT id || char(31) || ifnull(username,'') FROM credentials WHERE name = '\(name.replacingOccurrences(of: "'", with: "''"))' COLLATE NOCASE LIMIT 1;"
        guard let line = sqlite(htDB, sql)?.split(separator: "\n").first else { return nil }
        let parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && !parts[0].isEmpty ? (parts[0], parts[1]) : nil
    }

    static func ownLogin(_ name: String) -> (String, String)? {
        guard let raw = secretGet(ownService, name), let d = AP.parse(raw) as? J else { return nil }
        return (AP.str(d["u"]), AP.str(d["p"]))
    }

    func credential(name: String, purpose: String, reenter: Bool, message: String?) throws -> (String, String) {
        loginLock.lock(); defer { loginLock.unlock() }
        let rec = APMacServices.htLogin(name)
        let own = APMacServices.ownLogin(name)
        if !reenter {
            if let r = rec, let pw = APMacServices.secretGet(APMacServices.htService, r.id) { return (r.user, pw) }
            if let o = own, !o.1.isEmpty { return o }
        }
        guard let w = window, let ans = w.askLogin(name: name, purpose: purpose, user: rec?.user ?? own?.0 ?? "",
                                                   message: message ?? "Enter your \(name) login. It's kept in this Mac's Keychain, shared with the Approved app.") else {
            throw APError("No login entered.")
        }
        try loginKeep(name, user: ans.0, password: ans.1, rec: rec)
        return ans
    }

    private func loginKeep(_ name: String, user: String, password: String, rec: (id: String, user: String)?) throws {
        if let r = rec, r.user == user {
            if !APMacServices.secretSet(APMacServices.htService, r.id, password, "HomeTools login") { throw APError("The login could not be kept in the Keychain.") }
        } else if !APMacServices.secretSet(APMacServices.ownService, name, AP.json(["u": user, "p": password] as J), "Approved login") {
            throw APError("The login could not be kept in the Keychain.")
        }
        log("APPROVED-7 the Elvis login was entered and kept in the Keychain", warn: false)
    }

    func loginStatus(_ name: String) -> J {
        if let r = APMacServices.htLogin(name), APMacServices.secretGet(APMacServices.htService, r.id) != nil {
            return ["available": true, "saved": true, "username": r.user, "shared": true, "where": "Keychain (shared with HomeTools)"]
        }
        if let o = APMacServices.ownLogin(name) {
            return ["available": true, "saved": true, "username": o.0, "shared": false, "where": "Keychain"]
        }
        return ["available": true, "saved": false, "username": "", "shared": false, "where": ""]
    }

    func loginSave(_ name: String, user: String, password: String?) throws {
        let rec = APMacServices.htLogin(name)
        var pw = password ?? ""
        if pw.isEmpty {
            if let r = rec, let p = APMacServices.secretGet(APMacServices.htService, r.id) { pw = p }
            else if let o = APMacServices.ownLogin(name) { pw = o.1 }
        }
        if pw.isEmpty { throw APError("Enter the Elvis password.") }
        try loginKeep(name, user: user, password: pw, rec: rec)
    }
}
