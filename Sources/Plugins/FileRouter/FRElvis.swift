// FRElvis.swift - File Router plugin: what the router does in Elvis, asked of PhotoLab (alpha.167, user: plugins have
// no Elvis access of their own - PhotoLab's login, session and safeties; docs/PROTOCOL.md host.elvis.*). Searching and
// browsing (host.elvis.search / browse), folders, collections and "contains" relations, and uploads streamed by
// PhotoLab from the file on the drive (host.elvis.upload: a taken name skipped, Keep Both - Elvis's free name - or
// Replace - a new version, only after PhotoLab's confirmation of the whole batch, host.elvis.preflight).

import Foundation

struct FRElvisError: Error, CustomStringConvertible {
    let message: String
    let code: Int?
    /// "auth", "network", "exists", "notfound", "server", "cancelled", "refused"
    let kind: String?
    init(_ m: String, _ code: Int? = nil, _ kind: String? = nil) { message = m; self.code = code; self.kind = kind }
    var description: String { return message }
}

/// What the engine needs from Elvis (a stand-in answers it in the self-test).
protocol FRElvisAPI: AnyObject {
    func login(_ user: String, _ password: String) throws -> J
    func relogin() throws
    func logout()
    func folderExists(_ path: String) throws -> Bool
    func findCollection(_ folder: String, _ name: String) throws -> String?
    func existingNames(_ folder: String, _ names: [String]) throws -> [String: String]
    func collectionMembers(_ id: String) throws -> Set<String>
    func createFolder(_ path: String) throws
    func createCollection(_ folder: String, _ name: String) throws -> String
    func relate(_ collection: String, _ asset: String) throws
    /// Returns the asset id. `progress(sent, size)` and `cancelled` are called on other threads;
    /// `tick` about every 0.3 s on the calling thread while the file is sent.
    func upload(_ path: String, folder: String, autoRename: Bool, replaceID: String?,
                progress: @escaping (Int64, Int64) -> Void, cancelled: @escaping () -> Bool, tick: () -> Void) throws -> String
    /// alpha.157: whether Elvis has made the asset's preview yet (true / false), nil when this Elvis doesn't say.
    func previewReady(_ id: String) throws -> Bool?
    /// alpha.164: how many of these asset ids Elvis has (wherever they are now); nil when it doesn't say.
    func countIDs(_ ids: [String]) throws -> Int?
    /// alpha.164: who made an asset and when (assetCreator, assetCreated), nil when unknown.
    func assetInfo(_ id: String) throws -> J?
    /// alpha.164: the user signed in, if known.
    var signedInUser: String? { get }
    /// alpha.167: PhotoLab's one question before files are replaced by new versions (items: file, asset id, folder).
    /// The ids it may replace; nil: not asked (the self-test's stand-in).
    func confirmReplace(_ items: [(path: String, id: String, folder: String)]) throws -> Set<String>?
}

extension FRElvisAPI {
    func previewReady(_ id: String) throws -> Bool? { return nil }
    func countIDs(_ ids: [String]) throws -> Int? { return nil }
    func assetInfo(_ id: String) throws -> J? { return nil }
    var signedInUser: String? { return nil }
    func confirmReplace(_ items: [(path: String, id: String, folder: String)]) throws -> Set<String>? { return nil }
}

final class FRElvis: FRElvisAPI {
    /// PhotoLab's Elvis (the address in PhotoLab's Settings); the router's own server setting is no longer used.
    let server: String
    private var username: String?
    private(set) var serverVersion: String?

    init(_ server: String) throws { self.server = server }

    static func q(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func mb(_ n: Int64) -> String { return String(format: "%.1f MB", Double(n) / 1_048_576) }

    // MARK: Asking PhotoLab

    static func error(_ m: String, _ code: String) -> FRElvisError {
        let low = m.lowercased()
        if code == PluginProtocol.Code.timeout { return FRElvisError("PhotoLab did not answer in time (\(m)).", nil, "network") }
        if low.contains("not logged in") { return FRElvisError(m, 401, "auth") }
        if low.contains("already in elvis") || low.contains("already exists") { return FRElvisError(m, 409, "exists") }
        if low.hasPrefix("stopped") { return FRElvisError("Cancelled.", nil, "cancelled") }
        if low.contains("can't reach") || low.contains("broke off") { return FRElvisError(m, nil, "network") }
        if low.contains("no permission") || low.contains("not allowed") || low.contains("denied") { return FRElvisError(m, 403, "auth") }
        if low.contains("not done") || low.contains("refused") || low.contains("never") || low.contains("restore it first") || low.contains("archived") {
            return FRElvisError(m, nil, "refused")
        }
        if low.contains("doesn't have") { return FRElvisError(m, 404, "notfound") }
        return FRElvisError(m, nil, "server")
    }

    private func host(_ method: String, _ params: J, timeout: Double = 120) throws -> J {
        switch PluginKit.shared.callAndWait(method, params, timeout: timeout) {
        case .ok(let j): return j
        case .failure(let code, let m): throw FRElvis.error(m, code)
        }
    }

    // MARK: Session (PhotoLab's)

    /// PhotoLab logs in (asking the user if needed); `user` / `pw` are not used - the router keeps no Elvis login.
    @discardableResult
    func login(_ user: String, _ pw: String) throws -> J {
        let r = try host("host.elvis.login", [:], timeout: 1800)
        username = FR.str(r["username"])
        serverVersion = "PhotoLab"
        return ["loginSuccess": true, "username": username ?? ""]
    }

    func relogin() throws { _ = try login("", "") }

    func logout() {}

    // MARK: Reading

    func search(_ q: String, num: Int = 200, fields: String = "assetPath,folderPath,filename,name,assetDomain", start: Int = 0) throws -> [J] {
        return try host("host.elvis.search", ["q": q, "num": num, "start": start, "fields": fields], timeout: 180)["hits"] as? [J] ?? []
    }

    /// alpha.157 (a read: search): the asset's previewState - "yes" when made; "no" (or empty) while it waits.
    func previewReady(_ id: String) throws -> Bool? {
        guard let h = try search("id:" + FRElvis.q(id), num: 1, fields: "previewState,thumbnailState").first else { return nil }
        let m = h["metadata"] as? J ?? [:]
        guard let v = m["previewState"] ?? m["thumbnailState"] else { return nil }
        let st = FR.str(v).lowercased()
        return !(st.isEmpty || st == "no" || st == "pending" || st == "queued")
    }

    /// alpha.164 (searches, read only): the end-of-job count, 100 ids a request; who made a collection.
    func countIDs(_ ids: [String]) throws -> Int? {
        var found = 0
        var i = 0
        while i < ids.count {
            let chunk = Array(ids[i..<min(ids.count, i + 100)])
            i += 100
            let q = chunk.map { "id:" + FRElvis.q($0) }.joined(separator: " OR ")
            let o = try host("host.elvis.search", ["q": q, "num": 0, "fields": "assetPath"], timeout: 180)
            guard let n = FR.int(o["totalHits"]) else { return nil }
            found += n
        }
        return found
    }

    func assetInfo(_ id: String) throws -> J? {
        guard let h = try search("id:" + FRElvis.q(id), num: 1, fields: "assetCreator,assetCreated").first else { return nil }
        return h["metadata"] as? J
    }

    var signedInUser: String? { return username }

    func browse(_ path: String) throws -> [J] {
        return try host("host.elvis.browse", ["path": path], timeout: 120)["entries"] as? [J] ?? []
    }

    func folderExists(_ path: String) throws -> Bool {
        let parent = FR.dir(path), name = FR.base(path)
        for e in try browse(parent.isEmpty ? "/" : parent) {
            if FR.truthy(e["directory"]) && (FR.str(e["name"]) == name || FR.str(e["assetPath"]) == path) { return true }
        }
        return false
    }

    func findCollection(_ folder: String, _ name: String) throws -> String? {
        let target = "\(folder)/\(name).collection"
        for h in try search("assetPath:" + FRElvis.q(target), num: 10) {
            if FR.str((h["metadata"] as? J)?["assetPath"]).lowercased() == target.lowercased() { return FR.str(h["id"]) }
        }
        return nil
    }

    /// Which of these file names already exist directly in the folder: [lower name: asset id].
    func existingNames(_ folder: String, _ names: [String]) throws -> [String: String] {
        var found: [String: String] = [:]
        var i = 0
        while i < names.count {
            let part = Array(names[i..<min(names.count, i + 40)])
            i += 40
            let q = "folderPath:\(FRElvis.q(folder)) AND (\(part.map { "filename:" + FRElvis.q($0) }.joined(separator: " OR ")))"
            let wanted = Set(part.map { $0.lowercased() })
            for h in try search(q, num: part.count * 3) {
                let md = h["metadata"] as? J ?? [:]
                let fn = (FR.truthy(md["filename"]) ? FR.str(md["filename"]) : FR.str(md["name"])).lowercased()
                if wanted.contains(fn) && FR.str(md["folderPath"]).lowercased() == folder.lowercased() { found[fn] = FR.str(h["id"]) }
            }
        }
        return found
    }

    func collectionMembers(_ id: String) throws -> Set<String> {
        var ids = Set<String>()
        var start = 0
        while true {
            let hits = try search("relatedTo:\(id) relationTarget:child relationType:contains", num: 200, fields: "filename", start: start)
            for h in hits { ids.insert(FR.str(h["id"])) }
            if hits.count < 200 { return ids }
            start += 200
        }
    }

    // MARK: Writing (PhotoLab checks and does it)

    func createFolder(_ path: String) throws { _ = try host("host.elvis.createFolder", ["path": path]) }

    func createCollection(_ folder: String, _ name: String) throws -> String {
        let r = try host("host.elvis.createCollection", ["path": "\(folder)/\(name).collection"])
        let id = FR.str(r["id"])
        if id.isEmpty { throw FRElvisError("Elvis didn't confirm the new collection \(name).", nil, "server") }
        return id
    }

    func relate(_ collection: String, _ asset: String) throws {
        _ = try host("host.elvis.relate", ["collection": collection, "assets": [asset]])
    }

    func confirmReplace(_ items: [(path: String, id: String, folder: String)]) throws -> Set<String>? {
        if items.isEmpty { return [] }
        let list: [J] = items.map { ["id": $0.id, "file": $0.path, "folder": $0.folder] }
        let r = try host("host.elvis.preflight", ["title": "Replace \(items.count) file(s) in Elvis with new versions", "items": list], timeout: 24 * 3600)
        return Set((r["allowed"] as? [Any] ?? []).map { FR.str($0) })
    }

    // MARK: Upload (PhotoLab streams it from the drive)

    func upload(_ path: String, folder: String, autoRename: Bool, replaceID: String?,
                progress: @escaping (Int64, Int64) -> Void, cancelled: @escaping () -> Bool, tick: () -> Void) throws -> String {
        let name = FR.base(path)
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        var p: J = ["path": path, "folder": folder, "conflict": replaceID != nil ? "replace" : (autoRename ? "keepBoth" : "skip")]
        if let r = replaceID { p["replaceID"] = r }
        let sem = DispatchSemaphore(value: 0)
        var out: PluginReply?
        let call = PluginKit.shared.call("host.elvis.upload", p, progress: { j in
            progress((j["bytes"] as? NSNumber)?.int64Value ?? 0, size)
        }) { r in out = r; sem.signal() }
        var stopAsked = false
        while sem.wait(timeout: .now() + 0.3) == .timedOut {
            if cancelled() && !stopAsked { PluginKit.shared.cancel(call); stopAsked = true }
            tick()
        }
        if cancelled() { throw FRElvisError("Cancelled.", nil, "cancelled") }
        switch out {
        case .some(.ok(let j)):
            let id = FR.str(j["id"])
            if id.isEmpty { throw FRElvisError("Elvis didn't confirm the upload of \(name).", nil, "server") }
            return id
        case .some(.failure(let code, let m)):
            throw FRElvis.error(m, code)
        case .none:
            throw FRElvisError("PhotoLab did not answer about \(name).", nil, "network")
        }
    }
}
