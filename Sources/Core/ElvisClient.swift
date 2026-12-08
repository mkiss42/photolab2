// ElvisClient.swift
// 1.0.0-alpha.134: PhotoLab's one connection to the lab's WoodWing Elvis 6 server (PLAN.md, Decision Log
// 2026-12-08 "Elvis"). THIS IS THE ONLY FILE IN THE APP THAT TALKS TO ELVIS: tools/check_elvis.sh fails the
// build when any other app file names an Elvis service. (The Approved and File Router plugins still have
// their own clients until they are moved onto this one - a later release.)
//
// Stage 1 is read-only. The client knows exactly these services: apilogin, logout, profile, search, browse.
// It has no function that updates, moves, renames, copies, uploads, creates, removes or restores anything,
// and it never asks for an original file: pictures come only from Elvis's own thumbnail and preview
// renditions (pictureURL refuses any other address). A service outside the list is refused before a
// request is made (--elvistest T-ELVIS-1..4, safety).
//
// Login: /services/apilogin (an API licence, so the web client keeps the normal ones). User name and
// password are kept in memory only, never on disk or in the Keychain. Elvis logs a session out whenever it
// likes, and says so in several ways (HTTP 401, HTTP 200 with errorcode 401, an HTML "401 Not logged in"
// page): every answer is checked, and on "not logged in" the client logs in again - once, under one lock,
// so ten requests in flight log in once - and repeats the request once. No timers.
//
// Every call blocks: never call it on the main thread.

import Foundation

struct ElvisError: Error, CustomStringConvertible {
    enum Kind { case notLoggedIn, auth, network, server, blocked, setup }
    let kind: Kind
    let message: String
    let code: Int?
    init(_ kind: Kind, _ message: String, code: Int? = nil) { self.kind = kind; self.message = message; self.code = code }
    var description: String { return message }
}

struct ElvisResponse {
    let status: Int
    let data: Data
    let error: String?
}

/// How a request leaves the Mac. --elvistest uses a stand-in that answers from memory (nothing is sent).
protocol ElvisTransport: AnyObject {
    func send(_ request: URLRequest) -> ElvisResponse
}

final class ElvisURLTransport: ElvisTransport {
    private let session: URLSession

    init(timeout: TimeInterval = 60) {
        let c = URLSessionConfiguration.ephemeral          // nothing kept on disk
        c.timeoutIntervalForRequest = timeout
        c.httpShouldSetCookies = true
        c.httpCookieAcceptPolicy = .always
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 8
        c.httpAdditionalHeaders = ["User-Agent": "PhotoLab/" + ElvisClient.appVersion]
        session = URLSession(configuration: c)
    }

    func send(_ request: URLRequest) -> ElvisResponse {
        let sem = DispatchSemaphore(value: 0)
        var out = ElvisResponse(status: 0, data: Data(), error: "no answer")
        session.dataTask(with: request) { d, r, e in
            out = ElvisResponse(status: (r as? HTTPURLResponse)?.statusCode ?? 0, data: d ?? Data(), error: e?.localizedDescription)
            sem.signal()
        }.resume()
        sem.wait()
        return out
    }
}

final class ElvisClient {
    static var appVersion = "?"

    /// Stage 1: the only Elvis services PhotoLab may call. POST only for logging in and out.
    static let allowedServices: Set<String> = ["apilogin", "logout", "profile", "search", "browse"]
    static let postServices: Set<String> = ["apilogin", "logout"]
    /// Belt and braces: a service whose name holds one of these is refused even if it were listed above.
    static let forbiddenWords = ["remove", "delete", "trash", "purge", "move", "copy", "rename", "update", "create", "upload",
                                 "checkin", "checkout", "undo", "revert", "promote", "version", "restore", "archive", "zip",
                                 "relation", "folder", "file", "original"]

    let server: String          // scheme://host[:port], no trailing slash
    let host: String
    private let scheme: String
    private let port: Int?
    private let transport: ElvisTransport
    private let lock = NSLock()          // token and login details
    private let authLock = NSLock()      // one login at a time
    private var token: String?
    private var user: String?
    private var password: String?
    private(set) var serverVersion: String?
    /// How many times this client logged in again by itself (the status and the self-test read it).
    private(set) var relogins = 0
    var log: (String) -> Void = { Log.shared?.info($0) }

    init(server: String, transport: ElvisTransport? = nil) throws {
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard let u = URL(string: s), let sc = u.scheme?.lowercased(), sc == "http" || sc == "https", let h = u.host, !h.isEmpty,
              u.path.isEmpty || u.path == "/" else {
            throw ElvisError(.setup, "The Elvis server address \u{201C}\(server)\u{201D} isn't valid. Use http://server or https://server (Settings > Elvis).")
        }
        self.server = s
        host = h.lowercased()
        scheme = sc
        port = u.port
        self.transport = transport ?? ElvisURLTransport()
    }

    // MARK: Login state (memory only)

    var isLoggedIn: Bool { lock.lock(); defer { lock.unlock() }; return token != nil }
    var userName: String? { lock.lock(); defer { lock.unlock() }; return user }
    private var currentToken: String? { lock.lock(); defer { lock.unlock() }; return token }

    /// Forget the session and the login details (no request).
    func forget() {
        lock.lock(); token = nil; user = nil; password = nil; lock.unlock()
    }

    /// Log in. The details are remembered (in memory) only once Elvis has accepted them, so a mistyped
    /// password is never sent again by a later automatic login.
    func login(user u: String, password p: String) throws {
        authLock.lock(); defer { authLock.unlock() }
        try doLogin(u, p)
        lock.lock(); user = u; password = p; lock.unlock()
        log("Elvis: logged in (server \(serverVersion ?? "version unknown"))")
    }

    /// Log out on the server too (best effort), then forget everything.
    func logout() {
        if isLoggedIn { _ = try? call("logout", [], retry: false) }
        forget()
        log("Elvis: logged out")
    }

    private func doLogin(_ u: String, _ p: String) throws {
        let any = try call("apilogin", [("username", u), ("password", p)], retry: false)
        guard let d = any as? [String: Any] else { throw ElvisError(.auth, "Elvis didn't answer the login as expected. Check the server address (Settings > Elvis).") }
        let ok = ElvisClient.truthy(d["loginSuccess"])
        let t = ElvisClient.str(d["authToken"])
        guard ok, !t.isEmpty else {
            let m = ElvisClient.str(d["loginFaultMessage"])
            throw ElvisError(.auth, m.isEmpty ? "Elvis refused the login." : m, code: 401)
        }
        lock.lock(); token = t; lock.unlock()
        let v = ElvisClient.str(d["serverVersion"])
        if !v.isEmpty { serverVersion = v }
    }

    /// Elvis said "not logged in" to a request made with `used`: log in again, unless another thread already did.
    private func relogin(after used: String?) throws {
        authLock.lock(); defer { authLock.unlock() }
        if let now = currentToken, now != used { return }          // someone else logged in meanwhile
        lock.lock(); let u = user, p = password; lock.unlock()
        guard let un = u, let pw = p else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
        do {
            try doLogin(un, pw)
            relogins += 1
            log("Elvis: the session had ended; logged in again (\(relogins) this session)")
        } catch let e as ElvisError where e.kind == .auth {
            forget()
            throw ElvisError(.notLoggedIn, "Elvis ended the session and didn't accept the login again (\(e.message)). Log in again.")
        }
    }

    // MARK: Requests

    static func check(_ service: String) throws {
        let low = service.lowercased()
        if !allowedServices.contains(low) || forbiddenWords.contains(where: { low.contains($0) }) {
            throw ElvisError(.blocked, "PhotoLab never calls the Elvis service \u{201C}\(service)\u{201D}.")
        }
    }

    private static let queryChars: CharacterSet = {
        var c = CharacterSet.alphanumerics
        c.insert(charactersIn: "-._~")
        return c
    }()

    static func encode(_ params: [(String, String)]) -> String {
        return params.map { k, v in
            (k.addingPercentEncoding(withAllowedCharacters: queryChars) ?? k) + "=" + (v.addingPercentEncoding(withAllowedCharacters: queryChars) ?? v)
        }.joined(separator: "&")
    }

    /// One service call: checked against the list, sent, "not logged in" answered by one login and one retry.
    func call(_ service: String, _ params: [(String, String)], retry: Bool = true) throws -> Any {
        try ElvisClient.check(service)
        let post = ElvisClient.postServices.contains(service)
        var attempt = 0
        while true {
            attempt += 1
            let used = currentToken
            if used == nil && service != "apilogin" { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
            var u = "\(server)/services/\(service)"
            if !post && !params.isEmpty { u += "?" + ElvisClient.encode(params) }
            guard let url = URL(string: u) else { throw ElvisError(.setup, "Bad Elvis address.") }
            var req = URLRequest(url: url)
            req.httpMethod = post ? "POST" : "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if post {
                req.httpBody = ElvisClient.encode(params).data(using: .utf8)
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
            if let t = used, service != "apilogin" { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
            let r = transport.send(req)
            if let e = r.error { throw ElvisError(.network, "Can't reach Elvis at \(host) (\(e)).") }
            if service != "apilogin" && ElvisClient.isNotLoggedIn(status: r.status, body: r.data) {
                if retry && attempt == 1 {
                    try relogin(after: used)
                    continue
                }
                if retry { throw ElvisError(.notLoggedIn, "Elvis still says \u{201C}not logged in\u{201D} after logging in again.") }
                throw ElvisError(.notLoggedIn, "Not logged in to Elvis.")
            }
            return try ElvisClient.parse(status: r.status, body: r.data)
        }
    }

    /// Every way Elvis says the session is over.
    static func isNotLoggedIn(status: Int, body: Data) -> Bool {
        if status == 401 { return true }
        let head = String(decoding: body.prefix(4096), as: UTF8.self)
        if head.contains("401 Not logged in") { return true }
        if head.contains("errorcode"), let d = (try? JSONSerialization.jsonObject(with: body, options: [.allowFragments])) as? [String: Any] {
            return int(d["errorcode"]) == 401
        }
        return false
    }

    static func parse(status: Int, body: Data) throws -> Any {
        let text = String(decoding: body.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty || text.isEmpty {
            if status >= 400 { throw ElvisError(.server, "Elvis answered HTTP \(status).", code: status) }
            return [String: Any]()
        }
        guard let any = try? JSONSerialization.jsonObject(with: body, options: [.allowFragments]) else {
            let short = String(text.prefix(160))
            throw ElvisError(.server, status >= 400 ? "Elvis answered HTTP \(status): \(short)" : "Elvis's answer wasn't JSON: \(short)", code: status)
        }
        if let d = any as? [String: Any], let code = int(d["errorcode"]), code != 0 {
            var m = str(d["message"])
            if m.isEmpty { m = str(d["errorname"]) }
            throw ElvisError(.server, m.isEmpty ? "Elvis error \(code)." : m, code: code)
        }
        if status >= 400 { throw ElvisError(.server, "Elvis answered HTTP \(status).", code: status) }
        return any
    }

    // MARK: Reading

    func profile() throws -> [String: Any] {
        return try call("profile", []) as? [String: Any] ?? [:]
    }

    /// One page of a search. `fields` nil: every field (only for one asset at a time).
    func search(_ q: String, start: Int = 0, num: Int = 50, fields: [String]?, sort: String? = nil) throws -> [String: Any] {
        var p: [(String, String)] = [("q", q), ("start", String(start)), ("num", String(num)), ("returnHighlightedText", "false")]
        if let s = sort { p.append(("sort", s)) }
        if let f = fields { p.append(("metadataToReturn", f.joined(separator: ","))) }
        return try call("search", p) as? [String: Any] ?? [:]
    }

    /// The folders (and collections) directly inside an Elvis folder.
    func browse(_ path: String) throws -> [[String: Any]] {
        let any = try call("browse", [("path", path), ("includeFolders", "true"), ("includeAssets", "false")])
        return any as? [[String: Any]] ?? []
    }

    // MARK: Pictures (Elvis's own renditions only)

    /// The address of a thumbnail or preview Elvis gave in a search hit - only on this server, and only
    /// its thumbnail and preview renditions (never /file/: that would be the original, which can be on tape).
    /// The `?_=...` stamp is dropped, as the Elvis Browser does.
    func pictureURL(_ given: String) -> URL? {
        guard !given.isEmpty, let base = URL(string: server + "/"), let u0 = URL(string: given, relativeTo: base)?.absoluteURL,
              var c = URLComponents(url: u0, resolvingAgainstBaseURL: false) else { return nil }
        guard let sc = c.scheme?.lowercased(), sc == scheme, let h = c.host?.lowercased(), h == host, c.port == port else { return nil }
        c.query = nil
        c.fragment = nil
        guard ElvisClient.isRenditionPath(c.percentEncodedPath) else { return nil }
        return c.url
    }

    static func isRenditionPath(_ path: String) -> Bool {
        let markers: Set<String> = ["thumbnail", "preview", "file", "original", "zip", "services", "api", "download"]
        for part in path.split(separator: "/") {
            let p = part.lowercased()
            if markers.contains(p) { return p == "thumbnail" || p == "preview" }
        }
        return false
    }

    /// A thumbnail or preview picture (JPEG, PNG or GIF bytes). Same login handling as `call`.
    func picture(_ given: String) throws -> Data {
        guard let url = pictureURL(given) else {
            throw ElvisError(.blocked, "PhotoLab only shows Elvis's thumbnails and previews (refused another address).")
        }
        var attempt = 0
        while true {
            attempt += 1
            guard let used = currentToken else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("image/*", forHTTPHeaderField: "Accept")
            req.setValue("Bearer \(used)", forHTTPHeaderField: "Authorization")
            let r = transport.send(req)
            if let e = r.error { throw ElvisError(.network, "Can't reach Elvis at \(host) (\(e)).") }
            if !ElvisClient.isPicture(r.data) && ElvisClient.isNotLoggedIn(status: r.status, body: r.data) {
                if attempt == 1 { try relogin(after: used); continue }
                throw ElvisError(.notLoggedIn, "Elvis still says \u{201C}not logged in\u{201D} after logging in again.")
            }
            guard r.status == 200, ElvisClient.isPicture(r.data) else {
                throw ElvisError(.server, "Elvis didn't send a picture (HTTP \(r.status)).", code: r.status)
            }
            return r.data
        }
    }

    static func isPicture(_ d: Data) -> Bool {
        let b = [UInt8](d.prefix(4))
        if b.count < 4 { return false }
        if b[0] == 0xFF && b[1] == 0xD8 { return true }                                  // JPEG
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return true }  // PNG
        if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 { return true }                  // GIF
        return false
    }

    // MARK: Query helpers (Lucene classic syntax)

    /// A phrase in quotes ("..."), with quotes and backslashes escaped.
    static func quoted(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// One term with every query-syntax character escaped (a leading "-" would otherwise mean NOT).
    static func escapeTerm(_ s: String) -> String {
        var out = ""
        for c in s {
            if "+-!(){}[]^\"~*?:\\/&| \t".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    // MARK: Values (Elvis gives many as {"value": ..., "formatted": ...})

    static func value(_ x: Any?) -> Any? {
        if let d = x as? [String: Any], d.keys.contains("value") { return d["value"] }
        return x
    }

    static func str(_ x: Any?) -> String {
        guard let v = value(x) else { return "" }
        if v is NSNull { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return "\(v)"
    }

    static func int(_ x: Any?) -> Int? {
        let v = value(x)
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func double(_ x: Any?) -> Double? {
        let v = value(x)
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func truthy(_ x: Any?) -> Bool {
        let v = value(x)
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.intValue != 0 }
        if let s = v as? String { return ["true", "yes", "1"].contains(s.lowercased()) }
        return false
    }

    /// What a field holds, as text for people: "formatted" when Elvis gives one, lists joined.
    static func display(_ x: Any?) -> String {
        if let d = x as? [String: Any] {
            let f = str(d["formatted"])
            return f.isEmpty ? str(d["value"]) : f
        }
        if let a = x as? [Any] { return a.map { display($0) }.filter { !$0.isEmpty }.joined(separator: ", ") }
        return str(x)
    }
}
