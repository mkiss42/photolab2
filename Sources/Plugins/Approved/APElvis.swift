// APElvis.swift - Approved plugin: the Approved app's restricted Elvis 6 client (elvis.py), on File Router's
// session handling (login, cookies, csrfToken as X-CSRF-TOKEN, silent re-login). It only knows: login, logout,
// search, browse, update (metadata fields it was given, never file data) and move (adding or removing the
// approval suffix, same folder, refusing to replace). Any service that looks like a removal is refused before a
// request is made. Downloads of originals are saved by PhotoLab (host.files.download) with this session's cookie.

import Foundation

struct APElvisError: Error, CustomStringConvertible {
    let message: String
    let code: Int?
    let kind: String          // auth, network, exists, notfound, server, blocked
    init(_ m: String, _ code: Int? = nil, _ kind: String = "server") { message = m; self.code = code; self.kind = kind }
    var description: String { return message }
}

final class APElvis {
    static let userAgent = "PhotoLab-Approved/1.0"
    static let allowedServices: Set<String> = ["login", "logout", "search", "browse", "update", "move"]
    static let forbiddenWords = ["remove", "delete", "trash", "purge", "undelete", "revert", "empty", "clear"]
    static let hitFields = "assetPath,folderPath,filename,name,fileSize,assetModified,assetCreated,fileCreated,fileModified,assetCreator,assetModifier,extension,mediaType"
    static let fieldKeys = ["status", "approval_state", "approval_comment", "rating", "archive_reserved"]
    static let requiredKeys = ["status", "approval_state", "approval_comment", "rating"]
    static let fieldLabels = ["status": "Status", "approval_state": "Approval state", "approval_comment": "Approval Comment",
                              "rating": "Star rating", "archive_reserved": "Archive Reserved"]

    let server: String
    let host: String
    private var session: URLSession!
    private var cookies: HTTPCookieStorage!
    private var csrf: String?
    private var username: String?
    private var password: String?
    private(set) var serverVersion: String?
    /// Elvis field names this client may write (Settings).
    var allowedFields = Set<String>()

    init(_ server: String) throws {
        var s = AP.strip(server)
        while s.hasSuffix("/") { s.removeLast() }
        self.server = s
        guard let u = URL(string: s), let sc = u.scheme?.lowercased(), ["http", "https"].contains(sc), let h = u.host else {
            throw APElvisError("The server address “\(server)” isn't valid.", nil, "network")
        }
        host = h.lowercased()
        newSession()
    }

    private func newSession() {
        session?.invalidateAndCancel()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.httpShouldSetCookies = true
        c.httpCookieAcceptPolicy = .always
        c.httpAdditionalHeaders = ["User-Agent": APElvis.userAgent, "Accept": "application/json"]
        cookies = c.httpCookieStorage
        session = URLSession(configuration: c)
    }

    // MARK: plumbing

    static func q(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    static func esc(_ s: String) -> String {
        var out = ""
        for c in s { if "+-&|!(){}[]^\"~*?:\\/ ".contains(c) { out.append("\\") }; out.append(c) }
        return out
    }
    static func val(_ x: Any?) -> Any? {
        if let d = x as? J, d.keys.contains("value") { return d["value"] }
        return x
    }
    static func sval(_ x: Any?) -> String { return AP.str(val(x)) }

    private static let allowedChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
    static func encode(_ params: [(String, String)]) -> String {
        return params.map { k, v in
            (k.addingPercentEncoding(withAllowedCharacters: allowedChars) ?? k) + "=" + (v.addingPercentEncoding(withAllowedCharacters: allowedChars) ?? v)
        }.joined(separator: "&")
    }

    private func check(_ service: String) throws {
        let low = service.lowercased()
        if !APElvis.allowedServices.contains(low) || APElvis.forbiddenWords.contains(where: { low.contains($0) }) {
            throw APElvisError("Approved never calls the Elvis service “\(service)”.", nil, "blocked")
        }
    }

    private func send(_ req: URLRequest) throws -> (Data, Int) {
        let sem = DispatchSemaphore(value: 0)
        var out: (Data?, URLResponse?, Error?) = (nil, nil, nil)
        session.dataTask(with: req) { d, r, e in out = (d, r, e); sem.signal() }.resume()
        sem.wait()
        if let e = out.2 { throw APElvisError("Can't reach \(server) (\(e.localizedDescription)).", nil, "network") }
        return (out.0 ?? Data(), (out.1 as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func parse(_ body: Data, _ status: Int) throws -> Any {
        let text = String(data: body, encoding: .utf8) ?? ""
        if AP.strip(text).isEmpty { return J() }
        guard let data = try? JSONSerialization.jsonObject(with: body, options: [.allowFragments]) else {
            if status >= 400 { throw APElvisError("Elvis answered with an error page (HTTP \(status)).", status, "server") }
            return text
        }
        if let d = data as? J, AP.truthy(d["errorcode"]) {
            let code = AP.int(d["errorcode"]) ?? 0
            let msg = AP.truthy(d["message"]) ? AP.str(d["message"]) : AP.truthy(d["errorname"]) ? AP.str(d["errorname"]) : "Elvis error \(code)"
            let kind = (code == 401 || code == 403) ? "auth" : msg.contains("AlreadyExists") ? "exists" : code == 404 ? "notfound" : "server"
            throw APElvisError(msg, code, kind)
        }
        return data
    }

    func request(_ method: String, _ service: String, _ params: [(String, String)] = [], form: [(String, String)]? = nil,
                 retryAuth: Bool = true) throws -> Any {
        try check(service)
        var u = "\(server)/services/\(service)"
        if !params.isEmpty { u += "?" + APElvis.encode(params) }
        guard let url = URL(string: u) else { throw APElvisError("Bad Elvis address.", nil, "network") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let f = form {
            req.httpBody = APElvis.encode(f).data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else if method == "POST" {
            req.httpBody = Data()
        }
        if method == "POST", let c = csrf { req.setValue(c, forHTTPHeaderField: "X-CSRF-TOKEN") }
        let (body, status) = try send(req)
        do {
            let data = try APElvis.parse(body, status)
            if status >= 400 && !(data is J) {
                throw APElvisError("Elvis answered HTTP \(status).", status, (status == 401 || status == 403) ? "auth" : "server")
            }
            return data
        } catch let e as APElvisError {
            if e.kind == "auth", retryAuth, password != nil, service != "login" {
                try relogin()
                return try request(method, service, params, form: form, retryAuth: false)
            }
            throw e
        }
    }

    // MARK: session

    func login(_ user: String, _ pw: String) throws {
        let data = try request("POST", "login", form: [("username", user), ("password", pw)], retryAuth: false)
        guard let d = data as? J, AP.truthy(d["loginSuccess"]) else {
            let msg = (data as? J).flatMap { AP.truthy($0["loginFaultMessage"]) ? AP.str($0["loginFaultMessage"]) : nil }
            throw APElvisError(msg ?? "Elvis refused the login.", 401, "auth")
        }
        csrf = d["csrfToken"].map { AP.str($0) }
        serverVersion = d["serverVersion"].map { AP.str($0) }
        username = user
        password = pw
    }

    func relogin() throws {
        guard let u = username, let p = password else { return }
        newSession()
        csrf = nil
        try login(u, p)
    }

    func logout() { _ = try? request("POST", "logout", retryAuth: false) }

    /// The session's cookie for a download from this server (PhotoLab saves the file).
    func downloadHeaders(_ url: URL) -> [String: String] {
        var h = HTTPCookie.requestHeaderFields(with: cookies.cookies(for: url) ?? [])
        h["User-Agent"] = APElvis.userAgent
        return h
    }

    func absolute(_ url: String) throws -> URL {
        guard !url.isEmpty else { throw APElvisError("Elvis gave no download address for this asset.", nil, "notfound") }
        guard let base = URL(string: server + "/"), let u = URL(string: url, relativeTo: base)?.absoluteURL else {
            throw APElvisError("Elvis gave a download address that isn't valid.", nil, "notfound")
        }
        if u.host?.lowercased() != host { throw APElvisError("Refusing to download from a different host.", nil, "blocked") }
        return u
    }

    // MARK: reading

    func search(_ q: String, num: Int = 200, fields: String = APElvis.hitFields, start: Int = 0) throws -> J {
        let d = try request("GET", "search", [("q", q), ("num", String(num)), ("start", String(start)), ("metadataToReturn", fields)])
        return d as? J ?? ["hits": [Any]()]
    }

    func searchHits(_ q: String, fields: String = APElvis.hitFields, page: Int = 100, limit: Int = 5000) throws -> [J] {
        var hits: [J] = [], start = 0
        while start < limit {
            let d = try search(q, num: page, fields: fields, start: start)
            let part = d["hits"] as? [J] ?? []
            hits += part
            start += part.count
            let total = AP.int(d["totalHits"])
            if part.isEmpty || part.count < page || (total != nil && start >= total!) { break }
        }
        return hits
    }

    func getAsset(_ id: String, fields: String? = nil) throws -> J {
        let f = APElvis.hitFields + (fields.map { $0.isEmpty ? "" : "," + $0 } ?? "")
        let d = try search("id:" + APElvis.esc(id), num: 1, fields: f)
        guard let h = (d["hits"] as? [J])?.first else { throw APElvisError("Elvis has no asset with id \(id).", 404, "notfound") }
        return h
    }

    static func meta(_ h: J) -> J { return h["metadata"] as? J ?? [:] }
    static func hitName(_ h: J) -> String { let m = meta(h); let n = sval(m["filename"]); return n.isEmpty ? sval(m["name"]) : n }

    /// One asset by what the user typed: a file name or a full Elvis path. (exact, near, last error)
    func findByName(_ text: String) throws -> ([J], [J], APElvisError?) {
        let t = AP.strip(text).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”"))
        guard !t.isEmpty else { return ([], [], nil) }
        let isPath = t.contains("/")
        let base = String(t.split(separator: "/").last ?? Substring(t))
        let stem = base.contains(".") ? AP.stem(base) : base
        let qs: [String] = isPath ? ["assetPath:" + APElvis.q("/" + t.trimmingCharacters(in: CharacterSet(charactersIn: "/")))]
            : ["filename:" + APElvis.q(base), "filename:" + APElvis.esc(base), APElvis.esc(base), "filename:*\(APElvis.esc(stem))*", "*\(APElvis.esc(stem))*"]
        var exact: [String: J] = [:], near: [String: J] = [:], last: APElvisError? = nil
        for q in qs {
            let hits: [J]
            do { hits = try searchHits(q, page: 50, limit: 200) } catch let e as APElvisError {
                if e.kind == "auth" || e.kind == "network" { throw e }
                last = e; continue
            }
            for h in hits {
                let nm = APElvis.hitName(h), pth = APElvis.sval(APElvis.meta(h)["assetPath"]), id = AP.str(h["id"])
                if isPath {
                    if pth.lowercased() == ("/" + t.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased() { exact[id] = h }
                } else if nm.lowercased() == base.lowercased() || (!base.contains(".") && AP.stem(nm).lowercased() == base.lowercased()) {
                    exact[id] = h
                } else if nm.lowercased().contains(stem.lowercased()) {
                    near[id] = h
                }
            }
            if !exact.isEmpty { break }
        }
        return (Array(exact.values), Array(near.values), last)
    }

    /// Assets whose file name contains the shot number, under only the folders given (recursively).
    func findShot(_ shot: String, roots: [String], cancelled: () -> Bool, onFolder: (String, Int, Int) -> Void) throws -> [J] {
        var found: [String: J] = [:]
        let needle = shot.lowercased()
        for (i, r0) in roots.enumerated() {
            let root = "/" + r0.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            onFolder(root, i, roots.count)
            let attempts = ["ancestorPaths:\(APElvis.q(root)) AND filename:*\(APElvis.esc(shot))*",
                            "ancestorPaths:\(APElvis.q(root)) AND \(APElvis.esc(shot))",
                            "assetPath:\(APElvis.q(root + "/*")) AND filename:*\(APElvis.esc(shot))*"]
            var last: APElvisError? = nil
            for q in attempts {
                if cancelled() { return Array(found.values) }
                let hits: [J]
                do { hits = try searchHits(q) } catch let e as APElvisError {
                    if e.kind == "auth" || e.kind == "network" { throw e }
                    last = e; continue
                }
                last = nil
                for h in hits {
                    let name = APElvis.hitName(h), path = APElvis.sval(APElvis.meta(h)["assetPath"])
                    if name.lowercased().contains(needle) && path.lowercased().hasPrefix(root.lowercased() + "/") { found[AP.str(h["id"])] = h }
                }
                break
            }
            if let e = last { throw e }
        }
        return Array(found.values)
    }

    /// Assets directly inside one Elvis folder (optionally of one extension).
    func folderAssets(_ folder: String, ext: String?) throws -> [J] {
        let base = "folderPath:" + APElvis.q(folder)
        var qs: [String] = []
        if let e = ext { qs.append(base + " AND extension:" + APElvis.q(e)) }
        qs.append(base)
        var last: APElvisError? = nil
        for (i, q) in qs.enumerated() {
            let hits: [J]
            do { hits = try searchHits(q, page: 100, limit: 2000) } catch let e as APElvisError {
                if e.kind == "auth" || e.kind == "network" { throw e }
                last = e; continue
            }
            var out: [J] = []
            for h in hits {
                let m = APElvis.meta(h)
                if APElvis.sval(m["folderPath"]).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) != folder.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) { continue }
                if let e = ext, !APElvis.hitName(h).lowercased().hasSuffix("." + e.lowercased()) { continue }
                out.append(h)
            }
            if !out.isEmpty || i == qs.count - 1 { return out }
        }
        if let e = last { throw e }
        return []
    }

    func existingNames(_ folder: String, _ names: [String]) throws -> [String: String] {
        var found: [String: String] = [:]
        for n in names {
            let d = try search("folderPath:\(APElvis.q(folder)) AND filename:\(APElvis.q(n))", num: 5)
            for h in d["hits"] as? [J] ?? [] {
                let fn = APElvis.hitName(h).lowercased()
                if fn == n.lowercased() && APElvis.sval(APElvis.meta(h)["folderPath"]).lowercased() == folder.lowercased() { found[fn] = AP.str(h["id"]) }
            }
        }
        return found
    }

    func fieldSample(_ name: String) throws -> String? {
        guard name.range(of: "^[A-Za-z0-9_.:-]+$", options: .regularExpression) != nil else { return nil }
        let d: J
        do { d = try search("\(name):*", num: 1, fields: "id,\(name)") } catch let e as APElvisError {
            if e.kind == "auth" || e.kind == "network" { throw e }
            return nil
        }
        for h in d["hits"] as? [J] ?? [] {
            let v = APElvis.meta(h)[name]
            if !AP.isNull(v), !AP.str(APElvis.val(v)).isEmpty { return AP.str(APElvis.val(v)) }
        }
        return nil
    }

    func fieldCaseMatch(_ name: String) throws -> String? {
        func cap(_ s: String, _ up: Bool) -> String {
            let first = String(s.prefix(1)), rest = String(s.dropFirst())
            return (up ? first.uppercased() : first.lowercased()) + rest
        }
        var c: Set<String> = [name.lowercased(), cap(name, true)]
        if name.lowercased().hasPrefix("cf_") && name.count > 3 {
            let rest = String(name.dropFirst(3))
            c.formUnion(["cf_" + cap(rest, true), "cf_" + cap(rest, false), "cf_" + rest.lowercased()])
        }
        for x in c.sorted() where x != name { if try fieldSample(x) != nil { return x } }
        return nil
    }

    /// The thumbnail (or preview) of a hit.
    func thumbnail(_ hit: J) throws -> (Data, String) {
        let u = try absolute(AP.str(hit["thumbnailUrl"]).isEmpty ? AP.str(hit["previewUrl"]) : AP.str(hit["thumbnailUrl"]))
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        let (d, st) = try send(req)
        guard st == 200 else { throw APElvisError("Elvis answered HTTP \(st) for the thumbnail.", st, st == 401 || st == 403 ? "auth" : "server") }
        return (d.prefix(8 << 20), "image/jpeg")
    }

    /// The first bytes of the original (the Test: can this login download it?).
    func originalStart(_ hit: J) throws -> Int {
        let u = try absolute(AP.str(hit["originalUrl"]))
        var req = URLRequest(url: u)
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        let (d, st) = try send(req)
        guard st == 200 || st == 206 else { throw APElvisError("Elvis answered HTTP \(st) for the download.", st, "server") }
        return d.count
    }

    // MARK: writing (metadata fields and the approval suffix only)

    func updateMetadata(_ id: String, _ fields: J) throws {
        let bad = fields.keys.filter { !allowedFields.contains($0) }
        if !bad.isEmpty { throw APElvisError("Approved isn't allowed to write the Elvis field(s): \(bad.sorted().joined(separator: ", "))", nil, "blocked") }
        _ = try request("POST", "update", form: [("id", id), ("metadata", AP.json(fields))])
    }

    /// Adds or removes the approval suffix in place: same folder, same id, never replacing another asset; afterwards
    /// the asset must carry the new name and the folder must hold as many assets as before.
    @discardableResult
    func renameAsset(_ id: String, _ newName: String) throws -> String {
        if newName.contains("/") || AP.strip(newName).isEmpty { throw APElvisError("Not a valid asset name: \(newName)", nil, "blocked") }
        let hit = try getAsset(id)
        let src = APElvis.sval(APElvis.meta(hit)["assetPath"])
        let folder = AP.dir(src).isEmpty ? "/" : AP.dir(src)
        let old = AP.base(src)
        let appending = APNames.originalName(newName) == old && APNames.hasApprovalSuffix(newName)
        let restoring = APNames.hasApprovalSuffix(old) && APNames.originalName(old) == newName
        if !(appending || restoring) { throw APElvisError("Approved only appends or removes the approval suffix when renaming in Elvis.", nil, "blocked") }
        let clash = try existingNames(folder, [newName])
        if !clash.isEmpty { throw APElvisError("Elvis already has an asset named \(newName) in \(folder).", 409, "exists") }
        let beforeD = try search("folderPath:" + APElvis.q(folder), num: 1)
        let before = AP.int(beforeD["totalHits"])
        let target = (folder == "/" ? "" : folder) + "/" + newName
        _ = try request("POST", "move", form: [("source", src), ("target", target), ("fileReplacePolicy", "THROW_EXCEPTION"),
                                                ("folderReplacePolicy", "THROW_EXCEPTION")])
        let after = try getAsset(id)
        if APElvis.hitName(after) != newName { throw APElvisError("Elvis did not rename the asset.", nil, "server") }
        let afterD = try search("folderPath:" + APElvis.q(folder), num: 1)
        let count = AP.int(afterD["totalHits"])
        if let b = before, let a = count, a != b {
            throw APElvisError("The number of assets in the folder changed during the rename (\(b) -> \(a)); stop and check Elvis.", nil, "server")
        }
        return target
    }

    // MARK: values

    static func sameValue(_ a: Any?, _ b: Any?) -> Bool {
        func n(_ x0: Any?) -> String {
            let x = val(x0)
            if AP.isNull(x) { return "" }
            if let nn = x as? NSNumber {
                if CFGetTypeID(nn) == CFBooleanGetTypeID() { return nn.boolValue ? "true" : "false" }
                return "#\(nn.doubleValue)"
            }
            let s = AP.str(x)
            if ["true", "false"].contains(AP.strip(s).lowercased()) { return AP.strip(s).lowercased() }
            if let d = Double(AP.strip(s)) { return "#\(d)" }
            return AP.strip(s.replacingOccurrences(of: "\r\n", with: "\n"))
        }
        return n(a) == n(b)
    }

    static func isPermissionError(_ e: Error) -> Bool {
        let t = "\(e)".lowercased()
        return t.contains("no permission") || t.contains("access is denied") || t.contains("not allowed to edit")
    }

    static func wanted(_ vals: J, _ text: String) -> J {
        return ["status": vals["status"] ?? "Final", "approval_state": vals["approval_state"] ?? "Approved", "approval_comment": text,
                "rating": vals["rating"] ?? 5, "archive_reserved": vals["archive_reserved"] ?? "True"]
    }

    static func coerce(_ key: String, _ value: Any, _ boolFields: [String]) -> Any {
        if boolFields.contains(key), let s = value as? String, ["true", "false"].contains(AP.strip(s).lowercased()) {
            return AP.strip(s).lowercased() == "true"
        }
        return value
    }

    static func fieldOK(_ key: String, _ got: Any?, _ want: Any?, looseComment: Bool = false) -> Bool {
        if key == "approval_comment" && looseComment { return AP.str(val(got)).lowercased().contains("approved by") }
        return sameValue(got, want)
    }

    /// A hit as the results list shows it.
    static func normalize(_ h: J) -> J {
        let m = meta(h)
        func g(_ k: String) -> Any? { return val(m[k]) }
        let folder = sval(m["folderPath"])
        return ["elvis_id": AP.str(h["id"]), "name": hitName(h), "path": sval(m["assetPath"]), "folder": folder,
                "size": AP.orNull(AP.i64(g("fileSize"))), "modified": AP.orNull(g("fileModified") ?? g("assetModified")),
                "created": AP.orNull(g("fileCreated") ?? g("assetCreated")), "creator": sval(m["assetCreator"]),
                "modifier": sval(m["assetModifier"]), "original_url": AP.str(h["originalUrl"]),
                "thumb_url": AP.str(h["thumbnailUrl"]).isEmpty ? AP.str(h["previewUrl"]) : AP.str(h["thumbnailUrl"])]
    }
}
