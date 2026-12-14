// FRHost.swift - File Router plugin: the engine's services on a Mac. Reading metadata, copying, making
// folders and saving the shared settings/History go through PhotoLab (plugins never change files); so does
// everything in Elvis (alpha.167: PhotoLab's login and session - nothing kept here); "then open" opens Mac apps.

import AppKit

final class FRMacServices: FRServices {
    weak var window: FRWindow?
    private let kit = PluginKit.shared

    // MARK: PhotoLab

    func readMeta(_ paths: [String]) throws -> [String: J] {
        let r = kit.callAndWait("host.exif.read", ["files": paths, "args": FRMeta.readArgs], timeout: 120 + Double(paths.count) * 5)
        guard let res = r.result else { throw FRJobError(r.message ?? "PhotoLab did not answer") }
        var out: [String: J] = [:]
        for rec in res["records"] as? [J] ?? [] { if let p = rec["SourceFile"] as? String { out[p] = rec } }
        return out
    }

    func copy(_ sources: [String], into: String, conflict: String, progress: @escaping (Int64) -> Void, cancelled: @escaping () -> Bool) -> J {
        let sem = DispatchSemaphore(value: 0)
        var out: J = [:]
        let id = kit.call("host.files.copy", ["sources": sources, "into": into, "conflict": conflict], progress: { p in
            if let b = (p["bytes"] as? NSNumber)?.int64Value { progress(b) }
        }) { r in
            if let res = r.result { out = res } else { out = ["error": r.message ?? "PhotoLab could not copy it."] }
            sem.signal()
        }
        var asked = false
        while sem.wait(timeout: .now() + 0.3) == .timedOut {
            if cancelled() && !asked { asked = true; kit.cancel(id) }
        }
        return out
    }

    func makeFolders(_ paths: [String]) throws {
        let r = kit.callAndWait("host.files.makeFolders", ["paths": paths], timeout: 120)
        if r.result == nil { throw FRJobError(r.message ?? "PhotoLab could not make the folders.") }
    }

    func writeShared(_ path: String, _ text: String) -> Bool {
        return kit.callAndWait("host.sharedText.write", ["path": path, "text": text], timeout: 60).result != nil
    }

    func emit(_ job: J) {
        window?.event("job", job)
        DispatchQueue.main.async { [weak self] in self?.window?.jobSeen(job) }      // alpha.157: hide / stay on top, busy
        FRRoute.heard(job)                  // alpha.147: Turnover waits for its routing to finish
    }
    func log(_ text: String, warn: Bool) { kit.log(FR.ascii(text), warn: warn) }
    func attention(_ on: Bool) {
        if on { DispatchQueue.main.async { [weak self] in self?.window?.reveal() } }
    }
    func foldersChanged(_ folders: [String]) { kit.foldersChanged(folders) }
    func makeElvis(_ server: String) throws -> FRElvisAPI { return try FRElvis(server) }

    // MARK: Elvis login - none here (alpha.167, user): PhotoLab logs in to Elvis and keeps the login in memory only.
    // The router keeps no Elvis password (no Keychain) and asks PhotoLab for everything it does in Elvis.

    func credential(name: String, purpose: String, reenter: Bool, message: String?) throws -> (String, String) {
        return ("", "")         // FRElvis.login asks PhotoLab, which asks the user if it isn't logged in
    }

    // MARK: "Then open": Mac apps

    static func appsByName() -> [String: String] {
        var out: [String: String] = [:]
        for d in ["/Applications", FR.join(NSHomeDirectory(), "Applications")] {
            for n in ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).sorted() where n.hasSuffix(".app") {
                let low = String(n.dropLast(4)).lowercased()
                if out[low] == nil { out[low] = FR.join(d, n) }
            }
        }
        return out
    }

    static func targets() -> [J] {
        var out: [J] = []
        for (_, path) in appsByName().sorted(by: { $0.key < $1.key }) {
            let info = Bundle(path: path)?.infoDictionary ?? [:]
            let bid = FR.str(info["CFBundleIdentifier"])
            if bid.hasPrefix("com.smp.photolab") { continue }
            let name = FR.str(info["CFBundleDisplayName"] ?? info["CFBundleName"]).isEmpty ? String(FR.base(path).dropLast(4)) : FR.str(info["CFBundleDisplayName"] ?? info["CFBundleName"])
            out.append(["ref": bid.isEmpty ? path : "app:" + bid.lowercased(), "kind": "app", "name": name,
                        "bundle_id": bid.isEmpty ? NSNull() as Any : bid as Any, "exists": true])
        }
        return out
    }

    func openTarget(_ params: J) -> J {
        let ref = FR.str(params["ref"]), name = FR.str(params["name"]), kind = FR.str(params["kind"])
        let ctx = params["context"] as? J ?? [:]
        let folders = ctx["folders"] as? [Any] ?? []
        let list = (folders.isEmpty ? ctx["paths"] as? [Any] ?? [] : folders).map { FR.str($0) }
        let items = list.filter { FileManager.default.fileExists(atPath: $0) }
        var path: String? = nil
        if ref.hasPrefix("app:") && !ref.hasPrefix("app:path-") {
            path = NSWorkspace.shared.absolutePathForApplication(withBundleIdentifier: String(ref.dropFirst(4)))
        }
        if path == nil && ref.hasPrefix("/") && FileManager.default.fileExists(atPath: ref) { path = ref }
        if path == nil && !name.isEmpty { path = FRMacServices.appsByName()[name.lowercased()] }
        guard let app = path else {
            if kind == "module" || ref.hasPrefix("mod:") { return ["opened": false, "error": "\(name.isEmpty ? ref : name) isn't installed as an app on this Mac"] }
            return ["opened": false, "error": "\(name.isEmpty ? ref : name) isn't installed on this Mac."]
        }
        let p = Process()
        p.launchPath = "/usr/bin/open"
        p.arguments = ["-a", app] + items
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.launch()
        p.waitUntilExit()
        let ok = p.terminationStatus == 0
        kit.log("FROUTER-8 opened the next app with \(items.count) item(s): \(ok ? "ok" : "failed")", warn: !ok)
        return ["opened": ok, "error": ok ? NSNull() as Any : FR.strip(String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "") as Any]
    }
}
