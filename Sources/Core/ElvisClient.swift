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
// alpha.141 (user, Decision Log 2026-12-08 "Elvis transfers"): three more services, each reachable only
// through its own function, never through `call`: create (a new asset from a file, or a new collection -
// never over an asset that is there: the path is asked for first, and Elvis refuses a taken path itself),
// createFolder, createRelation (only "contains", only from a collection: adding to a collection). And one
// kind of download: an original, only after Elvis said, a moment before, that the asset is not archived
// (downloadOriginal; Elvis would otherwise ask the tape library for it), and only kept when its size is
// exactly the size Elvis gives (an error page in place of the file is never saved). Still no update, move,
// rename, copy, remove, checkout, version or restore service of any kind (T-ELVIS-1..8, safety).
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
    /// alpha.141: a POST whose multipart body is streamed from a file (never read into memory).
    func upload(_ request: URLRequest, body: ElvisUploadBody, progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool) -> ElvisResponse
    /// alpha.141: a GET whose answer is written by macOS to a temporary file. `receive` is called with that
    /// file, the HTTP status and the file's first bytes while the file is still there (macOS removes it after);
    /// what it returns or throws is the result.
    func download(_ request: URLRequest, progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool,
                  receive: @escaping (_ file: String, _ status: Int, _ head: Data) throws -> String) -> (placed: String?, error: Error?)
}

/// alpha.141: a multipart/form-data body - one file part - streamed from disk. The other fields go in the
/// address, as the Elvis Browser sends them.
struct ElvisUploadBody {
    let boundary: String
    let head: Data
    let tail: Data
    let file: String
    let fileSize: Int64
    /// alpha.146 (user): the most bytes a second to send (0: no limit) - asked as it goes, so a change counts at once.
    var limit: (() -> Int)? = nil
    var length: Int64 { return Int64(head.count) + fileSize + Int64(tail.count) }

    /// How much is read and sent at a time: 1 MB; under a speed limit a quarter second's worth (16 KB to 1 MB),
    /// so the pace is even.
    static func pieceSize(rate: Int) -> Int { return rate > 0 ? max(16 << 10, min(1 << 20, rate / 4)) : 1 << 20 }
    var contentType: String { return "multipart/form-data; boundary=" + boundary }

    init(file: String, name: String, size: Int64, boundary: String = "PhotoLab-" + UUID().uuidString) {
        self.boundary = boundary
        self.file = file
        fileSize = size
        let clean = name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_")
        var h = "--" + boundary + "\r\n"
        h += "Content-Disposition: form-data; name=\"Filedata\"; filename=\"" + clean + "\"\r\n"
        h += "Content-Type: application/octet-stream\r\n\r\n"
        head = Data(h.utf8)
        tail = Data(("\r\n--" + boundary + "--\r\n").utf8)
    }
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

    /// A session of its own for one transfer (progress comes through its delegate); long answers allowed.
    private static func transferSession(_ delegate: URLSessionDelegate) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 600             // no byte for 10 minutes: given up
        c.timeoutIntervalForResource = 7 * 24 * 3600
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpAdditionalHeaders = ["User-Agent": "PhotoLab/" + ElvisClient.appVersion]
        return URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
    }

    func upload(_ request: URLRequest, body: ElvisUploadBody, progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool) -> ElvisResponse {
        var inS: InputStream?
        var outS: OutputStream?
        Stream.getBoundStreams(withBufferSize: 256 * 1024, inputStream: &inS, outputStream: &outS)
        guard let input = inS, let output = outS, let reader = FileHandle(forReadingAtPath: body.file) else {
            return ElvisResponse(status: 0, data: Data(), error: "the file can't be read")
        }
        var req = request
        req.httpBodyStream = input
        req.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        req.setValue(String(body.length), forHTTPHeaderField: "Content-Length")
        let d = UploadDelegate(progress: progress, isCancelled: isCancelled)
        let session = ElvisURLTransport.transferSession(d)
        let task = session.dataTask(with: req)
        // The body is fed from another thread; it never waits on a full pipe for ever (the task's end stops it).
        let feeder = Thread {
            output.open()
            func put(_ data: Data) -> Bool {
                var off = 0
                while off < data.count {
                    if d.finished.value != 0 || isCancelled() { return false }
                    if !output.hasSpaceAvailable { usleep(2000); continue }
                    let n = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
                        guard let b = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                        return output.write(b.advanced(by: off), maxLength: data.count - off)
                    }
                    if n <= 0 { return false }
                    off += n
                }
                return true
            }
            var ok = put(body.head)
            var sent: Int64 = 0
            // alpha.146: a speed limit paces the body: after each piece, wait until the time it may take has passed
            var paceRate = 0
            var paceStart = Date()
            var paceBytes: Int64 = 0
            while ok && sent < body.fileSize {
                let rate = body.limit?() ?? 0
                if rate != paceRate { paceRate = rate; paceStart = Date(); paceBytes = 0 }
                let piece = ElvisUploadBody.pieceSize(rate: rate)
                let chunk = autoreleasepool { reader.readData(ofLength: piece) }
                if chunk.isEmpty { ok = false; break }          // the file got shorter: the size won't match
                ok = put(chunk)
                sent += Int64(chunk.count)
                if rate > 0 {
                    paceBytes += Int64(chunk.count)
                    let due = Double(paceBytes) / Double(rate)
                    while ok && Date().timeIntervalSince(paceStart) < due {
                        if d.finished.value != 0 || isCancelled() { ok = false; break }
                        if (body.limit?() ?? 0) != rate { break }
                        usleep(20_000)
                    }
                }
            }
            if ok { _ = put(body.tail) }
            reader.closeFile()
            output.close()
        }
        feeder.start()
        task.resume()
        d.done.wait()
        d.finished.value = 1
        session.finishTasksAndInvalidate()
        if let e = d.error { return ElvisResponse(status: d.status, data: d.data, error: isCancelled() ? "stopped" : e.localizedDescription) }
        return ElvisResponse(status: d.status, data: d.data, error: nil)
    }

    func download(_ request: URLRequest, progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool,
                  receive: @escaping (String, Int, Data) throws -> String) -> (placed: String?, error: Error?) {
        let d = DownloadDelegate(progress: progress, isCancelled: isCancelled, receive: receive)
        let session = ElvisURLTransport.transferSession(d)
        session.downloadTask(with: request).resume()
        d.done.wait()
        session.finishTasksAndInvalidate()
        if let e = d.receiveError { return (nil, e) }
        if let p = d.placed { return (p, nil) }
        if let e = d.error { return (nil, ElvisError(.network, isCancelled() ? "Stopped." : "The download broke off (\(e.localizedDescription)). Nothing was saved.")) }
        return (nil, ElvisError(.network, "The download broke off. Nothing was saved."))
    }
}

private final class UploadDelegate: NSObject, URLSessionDataDelegate {
    let progress: ((Int64) -> Void)?
    let isCancelled: () -> Bool
    let done = DispatchSemaphore(value: 0)
    let finished = AtomicFlag()
    var data = Data()
    var status = 0
    var error: Error?
    init(progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool) { self.progress = progress; self.isCancelled = isCancelled }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if isCancelled() { task.cancel(); return }
        progress?(totalBytesSent)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        completionHandler(nil)              // never sent twice from here: the client sends again, with a new body
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if self.data.count < 4 << 20 { self.data.append(data) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        self.error = error
        done.signal()
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let progress: ((Int64) -> Void)?
    let isCancelled: () -> Bool
    let receive: (String, Int, Data) throws -> String
    let done = DispatchSemaphore(value: 0)
    var placed: String?
    var receiveError: Error?
    var error: Error?
    init(progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool, receive: @escaping (String, Int, Data) throws -> String) {
        self.progress = progress; self.isCancelled = isCancelled; self.receive = receive
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if isCancelled() { downloadTask.cancel(); return }
        progress?(totalBytesWritten)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        var head = Data()
        if let h = FileHandle(forReadingAtPath: location.path) { head = h.readData(ofLength: 4096); h.closeFile() }
        do { placed = try receive(location.path, status, head) } catch { receiveError = error }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        self.error = error
        done.signal()
    }
}

/// A flag one thread sets and another reads.
final class AtomicFlag {
    private let lock = NSLock()
    private var v = 0
    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

final class ElvisClient {
    static var appVersion = "?"

    /// Stage 1: the only Elvis services PhotoLab may call. POST only for logging in and out.
    static let allowedServices: Set<String> = ["apilogin", "logout", "profile", "search", "browse"]
    static let postServices: Set<String> = ["apilogin", "logout"]
    /// alpha.141: the services that add to Elvis - each called only by its own function below (createFolder,
    /// createAsset, createCollection, addToCollection), never by `call`. All POST.
    static let writeServices: Set<String> = ["create", "createFolder", "createRelation"]
    /// Never sent with a write: replace policies, overwrite, asynchronous runs, another asset's id.
    static let refusedWriteParams: Set<String> = ["filereplacepolicy", "folderreplacepolicy", "overwrite", "async", "id", "autorename"]
    /// alpha.167 (user, Decision Log 2026-12-13 "Plugins through PhotoLab's Elvis"): the services that change an
    /// asset, each sent only by its own function - `update` (metadata fields: updateFields; the file itself, only for
    /// File Router's Replace: replaceFile) and `move` (only an in-place rename adding or removing a suffix:
    /// renameInPlace). Never a removal, never into another folder, never over another asset. All POST.
    static let changeServices: Set<String> = ["update", "move"]
    /// The only parameters a change may carry; move's two policies only ever THROW_EXCEPTION.
    static let changeParams: [String: Set<String>] = ["update": ["id", "metadata"], "move": ["source", "target", "filereplacepolicy", "folderreplacepolicy"]]
    static let changeForbiddenWords = ["remove", "delete", "trash", "purge", "copy", "checkin", "checkout", "undo", "revert", "promote",
                                       "version", "restore", "archive", "zip", "relation", "original"]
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
    /// alpha.150: the Elvis user logged in (restores are asked for under it); "" when none.
    var username: String { lock.lock(); defer { lock.unlock() }; return token == nil ? "" : (user ?? "") }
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
    func picture(_ given: String, timeout: TimeInterval? = nil) throws -> Data {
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
            if let t = timeout { req.timeoutInterval = t }      // alpha.149: Elvis makes a big preview on demand - it may take a while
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

    // MARK: Big previews (alpha.149, user) - only of assets Elvis says, a moment before, are not archived

    /// Elvis's preview address made for another size - as the Elvis Browser does it (maxWidth_1600 / maxHeight_1600
    /// changed; Elvis makes that size on demand). nil when the address has no 1600 size to change.
    static func sizedPreviewAddress(_ previewUrl: String, px: Int) -> String? {
        guard px > 0, previewUrl.contains("maxWidth_1600"), previewUrl.contains("maxHeight_1600") else { return nil }
        let n = min(7680, max(1600, px))
        return previewUrl.replacingOccurrences(of: "maxWidth_1600", with: "maxWidth_\(n)")
            .replacingOccurrences(of: "maxHeight_1600", with: "maxHeight_\(n)_quality_100")
    }

    /// The preview of asset `id` at about `px` pixels (the zoom in the preview). First Elvis is asked about the asset
    /// itself: archived (or no archived field set up) - nothing is asked for, because Elvis would fetch the original
    /// from tape to make it, past the restore queue (user: "every restore needs to be deliberate").
    func bigPreview(id: String, archivedField: String, px: Int) throws -> Data {
        guard !archivedField.isEmpty else {
            throw ElvisError(.setup, "High-res previews need the archived flag field (Settings > Elvis).")
        }
        guard ElvisClient.isAssetID(id) else { throw ElvisError(.blocked, "Refused: not an Elvis asset id.") }
        let d = try search("id:" + id, start: 0, num: 1, fields: ["assetPath", archivedField])
        guard let hit = (d["hits"] as? [[String: Any]] ?? []).first(where: { ElvisClient.str($0["id"]) == id }) else {
            throw ElvisError(.server, "Elvis doesn't have this asset any more.")
        }
        let md = hit["metadata"] as? [String: Any] ?? [:]
        if ElvisCatalog.isArchivedValue(md[archivedField]) {
            throw ElvisError(.blocked, "High res preview not available. This asset is archived.", code: 423)
        }
        guard let addr = ElvisClient.sizedPreviewAddress(ElvisClient.str(hit["previewUrl"]), px: px) else {
            throw ElvisError(.server, "Elvis has no bigger preview of this asset.")
        }
        log("Elvis: big preview of \(id) asked for (\(min(7680, max(1600, px))) px)")
        return try picture(addr, timeout: 300)
    }

    // MARK: Adding to Elvis (alpha.141) - never replacing, moving or removing

    /// The words a write's service may not contain (a check after the list, as for `call`).
    static let writeForbiddenWords = ["remove", "delete", "trash", "purge", "move", "copy", "rename", "update", "upload",
                                      "checkin", "checkout", "undo", "revert", "promote", "version", "restore", "archive", "zip", "original"]

    /// An Elvis path PhotoLab may create something at: absolute, no empty, "." or ".." part, not the top.
    static func isCreatablePath(_ p: String) -> Bool { return pathProblem(p) == nil }

    /// Why PhotoLab won't create something at `p` (nil: it will). alpha.149 (user): a name with an invisible control
    /// character (a carriage return, a tab - macOS allows them, and Elvis takes them) is no longer refused; only
    /// NUL, empty / "." / ".." parts and the top are. The answer names the part, so a refusal can be understood.
    static func pathProblem(_ p: String) -> String? {
        guard p.hasPrefix("/") else { return "it does not start at Elvis's top (/)" }
        guard p.count > 1 else { return "it is Elvis's top folder itself" }
        guard !p.hasSuffix("/") else { return "it ends with /" }
        for part in p.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty { return "it has an empty part (//)" }
            if part == "." || part == ".." { return "it has a \u{201C}\(part)\u{201D} part" }
            if part.unicodeScalars.contains(where: { $0.value == 0 }) { return "\u{201C}\(part)\u{201D} holds a NUL character" }
        }
        return nil
    }

    /// A name with its invisible characters shown (U+000D), for messages and the log.
    static func visible(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            if u.value < 0x20 || u.value == 0x7F { out += String(format: "[U+%04X]", u.value) } else { out.unicodeScalars.append(u) }
        }
        return out
    }

    /// An Elvis asset id as Elvis makes them (letters, digits, - and _). Anything else is refused, not sent.
    static func isAssetID(_ id: String) -> Bool {
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        return !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { ok.contains($0) }
    }

    /// alpha.168 (user): while PhotoLab's tutorial runs, nothing is added to or changed in Elvis (reading stays).
    static var changesPaused: String? {
        get { pauseLock.lock(); defer { pauseLock.unlock() }; return paused }
        set { pauseLock.lock(); paused = newValue; pauseLock.unlock() }
    }
    private static var paused: String?
    private static let pauseLock = NSLock()

    private static func checkWrite(_ service: String, _ params: [(String, String)], allowAutoRename: Bool = false) throws {
        if let why = changesPaused { throw ElvisError(.blocked, why) }
        if changeServices.contains(service) { try checkChange(service, params); return }
        let low = service.lowercased()
        guard writeServices.contains(service), !writeForbiddenWords.contains(where: { low.contains($0) }) else {
            throw ElvisError(.blocked, "PhotoLab never calls the Elvis service \u{201C}\(service)\u{201D}.")
        }
        for (k, v) in params where refusedWriteParams.contains(k.lowercased()) {
            // alpha.167 (user): a plugin's Keep Both - Elvis gives the new asset a free name (never over another)
            if allowAutoRename && service == "create" && k == "autoRename" && v == "true" { continue }
            throw ElvisError(.blocked, "PhotoLab never sends \u{201C}\(k)\u{201D} to Elvis.")
        }
    }

    /// alpha.167: an update or move - only its own parameters, move only ever refusing to replace.
    static func checkChange(_ service: String, _ params: [(String, String)]) throws {
        let low = service.lowercased()
        guard changeServices.contains(service), !changeForbiddenWords.contains(where: { low.contains($0) }),
              let ok = changeParams[service] else {
            throw ElvisError(.blocked, "PhotoLab never calls the Elvis service \u{201C}\(service)\u{201D}.")
        }
        for (k, v) in params {
            let lk = k.lowercased()
            guard ok.contains(lk) else { throw ElvisError(.blocked, "PhotoLab never sends \u{201C}\(k)\u{201D} with \(service).") }
            if lk.hasSuffix("replacepolicy") && v != "THROW_EXCEPTION" { throw ElvisError(.blocked, "PhotoLab never lets Elvis replace anything.") }
        }
        if service == "move" {
            let keys = Set(params.map { $0.0.lowercased() })
            guard keys.contains("filereplacepolicy"), keys.contains("folderreplacepolicy") else {
                throw ElvisError(.blocked, "A rename must refuse to replace anything.")
            }
        }
        if service == "update" {
            guard let id = params.first(where: { $0.0 == "id" })?.1, isAssetID(id) else { throw ElvisError(.blocked, "Refused: not an Elvis asset id.") }
        }
    }

    /// One write: checked, POSTed with its fields in the address (as the Elvis Browser does), "not logged in"
    /// answered by one login and one retry (Elvis did nothing with a request it refused as not logged in).
    /// alpha.167: `form` - the fields in the body (an update's metadata can be long), not the address.
    private func write(_ service: String, _ params: [(String, String)], form: Bool = false) throws -> Any {
        try ElvisClient.checkWrite(service, params)
        var attempt = 0
        while true {
            attempt += 1
            guard let used = currentToken else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
            guard let url = URL(string: "\(server)/services/\(service)" + (form ? "" : "?" + ElvisClient.encode(params))) else { throw ElvisError(.setup, "Bad Elvis address.") }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            if form {
                req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = ElvisClient.encode(params).data(using: .utf8)
            }
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("Bearer \(used)", forHTTPHeaderField: "Authorization")
            let r = transport.send(req)
            if let e = r.error { throw ElvisError(.network, "Can't reach Elvis at \(host) (\(e)). It may or may not have been done - look in Elvis.") }
            if ElvisClient.isNotLoggedIn(status: r.status, body: r.data) {
                if attempt == 1 { try relogin(after: used); continue }
                throw ElvisError(.notLoggedIn, "Elvis still says \u{201C}not logged in\u{201D} after logging in again.")
            }
            return try ElvisClient.parse(status: r.status, body: r.data)
        }
    }

    /// Whether an asset (or collection) is at exactly this Elvis path (asked fresh).
    func assetExists(_ assetPath: String) throws -> Bool {
        let d = try search("assetPath:" + ElvisClient.quoted(assetPath), start: 0, num: 5, fields: ["assetPath"])
        let low = assetPath.lowercased()
        return (d["hits"] as? [[String: Any]] ?? []).contains { h in
            ElvisClient.str((h["metadata"] as? [String: Any])?["assetPath"]).lowercased() == low
        }
    }

    /// A new, empty folder. A folder that is already there is fine (Elvis says so; nothing changes).
    func createFolder(_ path: String) throws {
        if let why = ElvisClient.pathProblem(path) { throw ElvisError(.blocked, "\u{201C}\(ElvisClient.visible(path))\u{201D} is not a folder PhotoLab can make in Elvis: \(why).") }
        let any = try write("createFolder", [("path", path)])
        if let d = any as? [String: Any] {
            for (_, v) in d {
                let t = ElvisClient.str(v).lowercased()
                if t.isEmpty || t.contains("created") || t.contains("exist") { continue }
                throw ElvisError(.server, "Elvis didn't make the folder \(path): \(ElvisClient.str(v))")
            }
        }
        log("Elvis: folder \(path) made (or was there)")
    }

    /// A new asset at `assetPath` from a local file, streamed. Never over another asset: the path is asked for
    /// first, and Elvis itself refuses a taken path when it is given explicitly. Returns the new asset's id and
    /// the size Elvis holds.
    /// alpha.167 (user): `autoRename` - a plugin's Keep Both: Elvis takes a free name ("name-1") when the path is
    /// taken; the path it chose is returned.
    func createAsset(file: String, size: Int64, at assetPath: String, progress: ((Int64) -> Void)? = nil,
                     isCancelled: @escaping () -> Bool = { false }, bytesPerSecond: (() -> Int)? = nil,
                     autoRename: Bool = false) throws -> (id: String, size: Int64?, path: String) {
        if let why = ElvisClient.pathProblem(assetPath) {
            throw ElvisError(.blocked, "\u{201C}\(ElvisClient.visible(assetPath))\u{201D} is not a place PhotoLab can upload to: \(why).")
        }
        guard !assetPath.lowercased().hasSuffix(".collection") else {
            throw ElvisError(.blocked, "\u{201C}\(assetPath)\u{201D} is not a place PhotoLab can upload to: a name ending in .collection is a collection.")
        }
        if assetPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            log("Elvis: uploading a name with invisible characters: \(ElvisClient.visible(Paths.lastComponent(assetPath)))")
        }
        var params: [(String, String)] = [("assetPath", assetPath), ("metadataToReturn", "assetPath,fileSize,filename")]
        if autoRename { params.append(("autoRename", "true")) }
        try ElvisClient.checkWrite("create", params, allowAutoRename: autoRename)
        // The path is asked for first - also a quick request that logs in again if Elvis has ended the session, so a
        // big upload is not sent into an ended one.
        let taken = try assetExists(assetPath)
        if taken && !autoRename { throw ElvisError(.blocked, "Already in Elvis: \(assetPath). Nothing was replaced.", code: 409) }
        let any: Any
        do {
            any = try sendFile("create", params, file: file, name: Paths.lastComponent(assetPath), size: size, progress: progress,
                               isCancelled: isCancelled, bytesPerSecond: bytesPerSecond, allowAutoRename: autoRename)
        } catch let e as ElvisError {
            if e.message.lowercased().contains("exist") { throw ElvisError(.blocked, "Already in Elvis: \(assetPath). Nothing was replaced.", code: 409) }
            throw e
        }
        guard let d = any as? [String: Any] else { throw ElvisError(.server, "Elvis didn't say what it made of \(assetPath).") }
        let id = ElvisClient.str(d["id"])
        guard !id.isEmpty else { throw ElvisError(.server, "Elvis didn't give the new asset's id for \(assetPath).") }
        let md = d["metadata"] as? [String: Any] ?? [:]
        let held = ElvisClient.int(md["fileSize"]).map { Int64($0) }
        var placed = ElvisClient.str(md["assetPath"])
        if placed.isEmpty { placed = assetPath }
        log("Elvis: uploaded \(placed) as \(id)\(placed != assetPath ? " (Elvis's free name)" : "")")
        return (id, held, placed)
    }

    /// A file streamed to `service` (create, or update for a Replace): checked, "not logged in" answered by one login
    /// and one retry. The one place a file is sent.
    private func sendFile(_ service: String, _ params: [(String, String)], file: String, name: String, size: Int64,
                          progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool, bytesPerSecond: (() -> Int)?,
                          allowAutoRename: Bool = false) throws -> Any {
        try ElvisClient.checkWrite(service, params, allowAutoRename: allowAutoRename)
        var attempt = 0
        while true {
            attempt += 1
            if isCancelled() { throw ElvisError(.network, "Stopped.") }
            guard let used = currentToken else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
            guard let url = URL(string: "\(server)/services/\(service)?" + ElvisClient.encode(params)) else { throw ElvisError(.setup, "Bad Elvis address.") }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("Bearer \(used)", forHTTPHeaderField: "Authorization")
            var body = ElvisUploadBody(file: file, name: name, size: size)
            body.limit = bytesPerSecond
            let r = transport.upload(req, body: body, progress: progress, isCancelled: isCancelled)
            if let e = r.error {
                if isCancelled() { throw ElvisError(.network, "Stopped. Elvis keeps nothing of an upload that did not finish.") }
                throw ElvisError(.network, "The upload broke off (\(e)). Look in Elvis before trying again.")
            }
            if ElvisClient.isNotLoggedIn(status: r.status, body: r.data) {
                if attempt == 1 { try relogin(after: used); continue }
                throw ElvisError(.notLoggedIn, "Elvis still says \u{201C}not logged in\u{201D} after logging in again.")
            }
            return try ElvisClient.parse(status: r.status, body: r.data)
        }
    }

    // MARK: Changing an asset (alpha.167, user) - fields, an in-place suffix rename, File Router's Replace

    /// One asset, asked fresh (nil: Elvis doesn't have it, or this login can't see it).
    func asset(_ id: String, fields: [String]) throws -> [String: Any]? {
        guard ElvisClient.isAssetID(id) else { throw ElvisError(.blocked, "Refused: not an Elvis asset id.") }
        let d = try search("id:" + id, start: 0, num: 1, fields: fields)
        return (d["hits"] as? [[String: Any]] ?? []).first { ElvisClient.str($0["id"]) == id }
    }

    /// Metadata fields of one asset. Every field is checked against the imported field definitions first
    /// (ElvisChanges.fieldProblem: known, editable, not a system field, not the archived flag); the asset is read
    /// fresh and a field Elvis writes into the file is refused while the asset is archived (it would make Elvis read
    /// the tape). Returns the values read back afterwards.
    func updateFields(id: String, set: [String: Any], archivedField: String) throws -> [String: Any] {
        guard !archivedField.isEmpty else { throw ElvisError(.setup, "Changes need the archived flag field (Settings > Elvis).") }
        guard !set.isEmpty else { throw ElvisError(.blocked, "Nothing to change.") }
        let keys = set.keys.sorted()
        guard let hit = try asset(id, fields: keys + ["assetPath", "assetDomain", archivedField]) else {
            throw ElvisError(.server, "Elvis doesn't have this asset any more (or this login can't see it). Nothing was changed.")
        }
        let md = hit["metadata"] as? [String: Any] ?? [:]
        let archived = ElvisCatalog.isArchivedValue(md[archivedField])
        for k in keys {
            if let why = ElvisChanges.fieldProblem(k, ElvisCatalog.shared.field(k), value: set[k] as Any, archived: archived, archivedField: archivedField) {
                throw ElvisError(.blocked, "\(k): \(why). Nothing was changed.")
            }
        }
        guard JSONSerialization.isValidJSONObject(set), let data = try? JSONSerialization.data(withJSONObject: set),
              data.count <= 65_536, let json = String(data: data, encoding: .utf8) else {
            throw ElvisError(.blocked, "Those values can't be sent to Elvis. Nothing was changed.")
        }
        _ = try write("update", [("id", id), ("metadata", json)], form: true)
        let after = try asset(id, fields: keys)
        log("Elvis: \(keys.count) field(s) of \(id) changed")
        return after?["metadata"] as? [String: Any] ?? [:]
    }

    /// Rename an asset where it is, only adding or removing a suffix (ElvisChanges.suffixRenameProblem): never into
    /// another folder, never over another asset (asked first, and Elvis is told to refuse), never an archived one.
    /// The folder's asset count is compared before and after. Returns the new path.
    func renameInPlace(id: String, newName: String, archivedField: String) throws -> String {
        guard !archivedField.isEmpty else { throw ElvisError(.setup, "Changes need the archived flag field (Settings > Elvis).") }
        guard let hit = try asset(id, fields: ["assetPath", "folderPath", "filename", "assetDomain", archivedField]) else {
            throw ElvisError(.server, "Elvis doesn't have this asset any more. Nothing was renamed.")
        }
        let md = hit["metadata"] as? [String: Any] ?? [:]
        if ElvisCatalog.isArchivedValue(md[archivedField]) { throw ElvisError(.blocked, "This asset is archived. You need to restore it first.") }
        if ElvisClient.str(md["assetDomain"]).lowercased() == "container" { throw ElvisError(.blocked, "Collections are not renamed this way.") }
        let src = ElvisClient.str(md["assetPath"])
        let old = Paths.lastComponent(src)
        if let why = ElvisChanges.suffixRenameProblem(old: old, new: newName) { throw ElvisError(.blocked, "\(old) \u{2192} \(newName): \(why).") }
        let folder = Paths.parent(src)
        let target = (folder == "/" ? "" : folder) + "/" + newName
        if let why = ElvisClient.pathProblem(target) { throw ElvisError(.blocked, "\(newName): \(why).") }
        if try assetExists(target) { throw ElvisError(.blocked, "Elvis already has \(newName) in that folder. Nothing was renamed.", code: 409) }
        let count = { () throws -> Int? in
            let d = try self.search("folderPath:" + ElvisClient.quoted(folder), start: 0, num: 0, fields: ["assetPath"])
            return ElvisClient.int(d["totalHits"])
        }
        let before = try count()
        _ = try write("move", [("source", src), ("target", target), ("fileReplacePolicy", "THROW_EXCEPTION"), ("folderReplacePolicy", "THROW_EXCEPTION")], form: true)
        let now = try asset(id, fields: ["assetPath"])
        let placed = ElvisClient.str((now?["metadata"] as? [String: Any])?["assetPath"])
        guard placed == target else { throw ElvisError(.server, "Elvis did not rename \(old) as asked (it is at \(placed.isEmpty ? "?" : placed)). Look in Elvis.") }
        let after = try count()
        if let b = before, let a = after, a != b {
            throw ElvisError(.server, "The number of assets in \(folder) changed during the rename (\(b) \u{2192} \(a)). Stop and look in Elvis.")
        }
        log("Elvis: \(id) renamed in place (suffix)")
        return target
    }

    /// File Router's Replace (user): a new file for an asset of the same name in the same folder - Elvis keeps the
    /// earlier one as a version. Refused for an archived asset or a collection, or when the name or folder differ.
    /// Returns the size Elvis holds afterwards.
    func replaceFile(id: String, file: String, size: Int64, name: String, folder: String, archivedField: String,
                     progress: ((Int64) -> Void)? = nil, isCancelled: @escaping () -> Bool = { false }) throws -> Int64? {
        guard !archivedField.isEmpty else { throw ElvisError(.setup, "Changes need the archived flag field (Settings > Elvis).") }
        guard let hit = try asset(id, fields: ["assetPath", "folderPath", "filename", "assetDomain", "fileSize", archivedField]) else {
            throw ElvisError(.server, "Elvis doesn't have this asset any more. Nothing was replaced.")
        }
        let md = hit["metadata"] as? [String: Any] ?? [:]
        if ElvisCatalog.isArchivedValue(md[archivedField]) { throw ElvisError(.blocked, "This asset is archived. You need to restore it first.") }
        if ElvisClient.str(md["assetDomain"]).lowercased() == "container" { throw ElvisError(.blocked, "A collection has no file to replace.") }
        let path = ElvisClient.str(md["assetPath"])
        guard Paths.lastComponent(path) == name, Paths.parent(path) == folder else {
            throw ElvisError(.blocked, "The asset is \(path), not \(folder)/\(name). Nothing was replaced.")
        }
        let any = try sendFile("update", [("id", id)], file: file, name: name, size: size, progress: progress,
                               isCancelled: isCancelled, bytesPerSecond: nil)
        _ = any
        let now = try asset(id, fields: ["fileSize"])
        log("Elvis: the file of \(id) replaced (a new version)")
        return ElvisClient.int((now?["metadata"] as? [String: Any])?["fileSize"]).map { Int64($0) }
    }

    /// A new, empty collection at `assetPath` (which must end in .collection). Never over another one.
    func createCollection(_ assetPath: String) throws -> String {
        guard ElvisClient.isCreatablePath(assetPath), assetPath.lowercased().hasSuffix(".collection"), assetPath.count > 12 else {
            throw ElvisError(.blocked, "\u{201C}\(assetPath)\u{201D} is not a collection PhotoLab can make.")
        }
        if try assetExists(assetPath) { throw ElvisError(.blocked, "A collection of that name is already there.", code: 409) }
        let any = try write("create", [("assetPath", assetPath), ("assetType", "collection")])
        let id = ElvisClient.str((any as? [String: Any])?["id"])
        log("Elvis: collection \(assetPath) made (\(id.isEmpty ? "id not given" : id))")
        return id
    }

    /// Put assets in a collection (a "contains" relation). Elvis is asked first that `collectionID` is a
    /// collection; members already in it are left alone. Nothing is copied or moved. Returns how many were added.
    func addToCollection(_ collectionID: String, assets: [String]) throws -> Int {
        guard ElvisClient.isAssetID(collectionID), assets.allSatisfy({ ElvisClient.isAssetID($0) }) else {
            throw ElvisError(.blocked, "Refused: not Elvis asset ids.")
        }
        let c = try search("id:" + collectionID, start: 0, num: 1, fields: ["assetDomain", "assetPath"])
        let hit = (c["hits"] as? [[String: Any]] ?? []).first { ElvisClient.str($0["id"]) == collectionID }
        let md = hit?["metadata"] as? [String: Any] ?? [:]
        guard hit != nil, ElvisClient.str(md["assetDomain"]).lowercased() == "container"
                || ElvisClient.str(md["assetPath"]).lowercased().hasSuffix(".collection") else {
            throw ElvisError(.blocked, "That is not an Elvis collection: nothing was added.")
        }
        var have = Set<String>()
        var i = 0
        let unique = Array(Set(assets)).sorted()
        while i < unique.count {
            let chunk = Array(unique[i..<min(unique.count, i + 50)])
            i += 50
            let q = "parentContainerIds:" + ElvisClient.quoted(collectionID) + " AND id:(" + chunk.joined(separator: " OR ") + ")"
            let d = try search(q, start: 0, num: chunk.count, fields: ["assetPath"])
            for h in d["hits"] as? [[String: Any]] ?? [] { have.insert(ElvisClient.str(h["id"])) }
        }
        var added = 0
        for a in unique where !have.contains(a) && a != collectionID {
            _ = try write("createRelation", [("relationType", "contains"), ("target1Id", collectionID), ("target2Id", a)])
            added += 1
        }
        log("Elvis: \(added) asset(s) added to collection \(collectionID)")
        return added
    }

    // MARK: Originals (alpha.141) - only of assets Elvis says are not archived, a moment before

    /// The address of an original Elvis gave for asset `id`: only on this server, only /file/<id>/...
    func originalURL(_ given: String, id: String) -> URL? {
        guard ElvisClient.isAssetID(id), !given.isEmpty, let base = URL(string: server + "/"),
              let u = URL(string: given, relativeTo: base)?.absoluteURL,
              let c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
        guard let sc = c.scheme?.lowercased(), sc == scheme, let h = c.host?.lowercased(), h == host, c.port == port else { return nil }
        let parts = c.percentEncodedPath.split(separator: "/").map { String($0) }
        guard parts.count >= 3, parts[0] == "file", parts[1] == id else { return nil }
        return u
    }

    /// Download asset `id`'s original. First Elvis is asked about the asset itself: when `archivedField` says it
    /// is archived (or no archived field is set up), nothing is downloaded - asking for it would make Elvis read
    /// the tape. The file Elvis sends is handed to `deliver` (FileOperations.receiveDownload: a checked copy
    /// into place) only when it is exactly the size Elvis gives for the asset. Returns where it was put.
    func downloadOriginal(id: String, archivedField: String, progress: ((Int64) -> Void)? = nil, isCancelled: @escaping () -> Bool = { false },
                          deliver: @escaping (_ file: String, _ name: String, _ size: Int64) throws -> String) throws -> String {
        guard !archivedField.isEmpty else {
            throw ElvisError(.setup, "Downloads need the archived flag field (Settings > Elvis), so that PhotoLab never asks Elvis for a file on tape.")
        }
        guard ElvisClient.isAssetID(id) else { throw ElvisError(.blocked, "Refused: not an Elvis asset id.") }
        let d = try search("id:" + id, start: 0, num: 1, fields: ["assetPath", "filename", "fileSize", "assetDomain", archivedField])
        guard let hit = (d["hits"] as? [[String: Any]] ?? []).first(where: { ElvisClient.str($0["id"]) == id }) else {
            throw ElvisError(.server, "Elvis doesn't have this asset any more.")
        }
        let md = hit["metadata"] as? [String: Any] ?? [:]
        if ElvisCatalog.isArchivedValue(md[archivedField]) {
            throw ElvisError(.blocked, "This asset is archived. You need to restore it first.")
        }
        if ElvisClient.str(md["assetDomain"]).lowercased() == "container" { throw ElvisError(.blocked, "A collection has no file to download.") }
        guard let sizeInt = ElvisClient.int(md["fileSize"]), sizeInt >= 0 else { throw ElvisError(.server, "Elvis didn't give the file's size, so the download could not be checked. Nothing was downloaded.") }
        let size = Int64(sizeInt)
        var name = ElvisClient.str(md["filename"])
        if name.isEmpty { name = Paths.lastComponent(ElvisClient.str(md["assetPath"])) }
        guard let url = originalURL(ElvisClient.str(hit["originalUrl"]), id: id) else {
            throw ElvisError(.blocked, "Elvis didn't offer this asset's original to this login.")
        }
        var attempt = 0
        while true {
            attempt += 1
            guard let used = currentToken else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("Bearer \(used)", forHTTPHeaderField: "Authorization")
            var relog = false
            let r = transport.download(req, progress: progress, isCancelled: isCancelled) { file, status, head in
                if ElvisClient.isNotLoggedIn(status: status, body: head) && attempt == 1 { relog = true; throw ElvisError(.notLoggedIn, "relogin") }
                guard status == 200 else { throw ElvisError(.server, "Elvis answered HTTP \(status) for \(name). Nothing was saved.", code: status) }
                var e: Int32 = 0
                let got = Sys.lstatInfo(file, &e)?.size ?? -1
                guard got == size else {
                    throw ElvisError(.server, "Elvis sent \(got) bytes for \(name), but the file has \(size). Nothing was saved.")
                }
                return try deliver(file, name, size)
            }
            if relog { try relogin(after: used); continue }
            if let e = r.error { throw e }
            guard let placed = r.placed else { throw ElvisError(.network, "The download of \(name) did not finish. Nothing was saved.") }
            log("Elvis: downloaded \(id) (\(size) bytes, size checked)")
            return placed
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
