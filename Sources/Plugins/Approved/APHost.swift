// APHost.swift - Approved plugin: everything it asks of PhotoLab and the Mac. Every change to a file is a
// PhotoLab request (host.*): the plugin itself only reads. The self-test puts a stand-in in its place.

import AppKit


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

    // MARK: Elvis login - none here (alpha.167, user): PhotoLab logs in to Elvis and keeps the login in memory only.
    // Approved keeps no Elvis password (no Keychain), and asks PhotoLab for everything it does in Elvis.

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

    func credential(name: String, purpose: String, reenter: Bool, message: String?) throws -> (String, String) {
        throw APError("Approved keeps no Elvis login: PhotoLab logs in to Elvis.")
    }

    func loginStatus(_ name: String) -> J {
        switch PluginKit.shared.callAndWait("host.elvis.session", [:], timeout: 30) {
        case .ok(let j):
            let user = AP.str(j["username"])
            return ["available": true, "saved": AP.truthy(j["loggedIn"]), "username": user, "shared": true, "where": "PhotoLab (in memory only)"]
        case .failure:
            return ["available": false, "saved": false, "username": "", "shared": true, "where": "PhotoLab"]
        }
    }

    func loginSave(_ name: String, user: String, password: String?) throws {
        throw APError("Approved keeps no Elvis login: PhotoLab logs in to Elvis.")
    }
}
