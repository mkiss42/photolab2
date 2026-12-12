// FRElvis.swift - File Router plugin: a minimal Elvis 6 (WoodWing Assets Server 6) client, as the File
// Router app's router/elvis.py. Signs in with the login service the Elvis web client uses
// (/services/login) as the user's own account: session cookies plus the csrfToken sent as X-CSRF-TOKEN on
// every POST. Uploads stream from disk (never held in memory). Cookies Elvis sets in any answer, an
// upload's included, are kept (the session's own cookie store). A refused session is fixed by signing
// in again once.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct FRElvisError: Error, CustomStringConvertible {
    let message: String
    let code: Int?
    /// "auth", "network", "exists", "notfound", "server", "cancelled"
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
}

extension FRElvisAPI {
    func previewReady(_ id: String) throws -> Bool? { return nil }
    func countIDs(_ ids: [String]) throws -> Int? { return nil }
    func assetInfo(_ id: String) throws -> J? { return nil }
    var signedInUser: String? { return nil }
}

final class FRElvis: NSObject, FRElvisAPI, URLSessionDataDelegate {
    static let userAgent = "PhotoLab-FileRouter/1.0"
    static let timeout: TimeInterval = 60

    let server: String
    private var session: URLSession!
    private var csrf: String?
    private var username: String?
    private var password: String?
    private(set) var serverVersion: String?

    init(_ server: String) throws {
        var s = server
        while s.hasSuffix("/") { s.removeLast() }
        self.server = s
        super.init()
        guard let u = URL(string: s), let sc = u.scheme?.lowercased(), ["http", "https"].contains(sc), u.host != nil else {
            throw FRElvisError("The server address “\(server)” isn't valid.", nil, "network")
        }
        newSession()
    }

    private func newSession() {
        session?.invalidateAndCancel()
        let c = URLSessionConfiguration.ephemeral      // its own cookie store, nothing kept on disk
        c.timeoutIntervalForRequest = FRElvis.timeout
        c.httpShouldSetCookies = true
        c.httpCookieAcceptPolicy = .always
        c.httpAdditionalHeaders = ["User-Agent": FRElvis.userAgent, "Accept": "application/json"]
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        ulock.lock(); uploads.removeAll(); ulock.unlock()
    }

    // MARK: Plumbing

    static func q(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")

    static func encode(_ params: [(String, String)]) -> String {
        return params.map { k, v in
            (k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k) + "=" + (v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)
        }.joined(separator: "&")
    }

    func url(_ service: String, _ params: [(String, String)] = []) -> URL {
        var u = "\(server)/services/\(service)"
        if !params.isEmpty { u += "?" + FRElvis.encode(params) }
        return URL(string: u)!
    }

    static func parse(_ body: Data, _ status: Int) throws -> Any {
        let text = String(data: body, encoding: .utf8) ?? ""
        if FR.strip(text).isEmpty { return J() }
        guard let data = try? JSONSerialization.jsonObject(with: body, options: [.allowFragments]) else {
            if status >= 400 { throw FRElvisError("Elvis answered with an error page (HTTP \(status)).", status, "server") }
            return text
        }
        if let d = data as? J, FR.truthy(d["errorcode"]) {
            let code = FR.int(d["errorcode"]) ?? 0
            let msg = FR.truthy(d["message"]) ? FR.str(d["message"]) : FR.truthy(d["errorname"]) ? FR.str(d["errorname"]) : "Elvis error \(code)"
            let kind = (code == 401 || code == 403) ? "auth" : msg.contains("AlreadyExists") ? "exists" : code == 404 ? "notfound" : "server"
            throw FRElvisError(msg, code, kind)
        }
        return data
    }

    /// One request, waited for (the engine runs on its own thread).
    private func send(_ req: URLRequest) throws -> (Data, Int) {
        let sem = DispatchSemaphore(value: 0)
        var out: (Data?, URLResponse?, Error?) = (nil, nil, nil)
        let t = session.dataTask(with: req) { d, r, e in out = (d, r, e); sem.signal() }
        t.resume()
        sem.wait()
        if let e = out.2 {
            throw FRElvisError("Can't reach \(server) (\(e.localizedDescription)).", nil, "network")
        }
        return (out.0 ?? Data(), (out.1 as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func request(_ method: String, _ service: String, _ params: [(String, String)] = [],
                         form: [(String, String)]? = nil, retryAuth: Bool = true) throws -> Any {
        var req = URLRequest(url: url(service, params))
        req.httpMethod = method
        if let f = form {
            req.httpBody = FRElvis.encode(f).data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else if method == "POST" {
            req.httpBody = Data()
        }
        if method == "POST", let c = csrf { req.setValue(c, forHTTPHeaderField: "X-CSRF-TOKEN") }
        let (body, status) = try send(req)
        do {
            let data = try FRElvis.parse(body, status)
            if status >= 400 && !(data is J) {
                throw FRElvisError("Elvis answered HTTP \(status).", status, (status == 401 || status == 403) ? "auth" : "server")
            }
            return data
        } catch let e as FRElvisError {
            if e.kind == "auth", retryAuth, password != nil, service != "login" {
                try relogin()
                return try request(method, service, params, form: form, retryAuth: false)
            }
            throw e
        }
    }

    // MARK: Session

    @discardableResult
    func login(_ user: String, _ pw: String) throws -> J {
        let data = try request("POST", "login", form: [("username", user), ("password", pw)], retryAuth: false)
        guard let d = data as? J, FR.truthy(d["loginSuccess"]) else {
            let msg = (data as? J).flatMap { FR.truthy($0["loginFaultMessage"]) ? FR.str($0["loginFaultMessage"]) : nil }
            throw FRElvisError(msg ?? "Elvis refused the login.", 401, "auth")
        }
        csrf = d["csrfToken"].map { FR.str($0) }
        serverVersion = d["serverVersion"].map { FR.str($0) }
        username = user
        password = pw
        return d
    }

    /// A fresh session (new cookies and token), e.g. before retrying a failed upload.
    func relogin() throws {
        guard let u = username, let p = password else { return }
        newSession()
        csrf = nil
        try login(u, p)
    }

    func logout() { _ = try? request("POST", "logout", retryAuth: false) }

    // MARK: Reading

    func search(_ q: String, num: Int = 200, fields: String = "assetPath,folderPath,filename,name,assetDomain", start: Int = 0) throws -> [J] {
        let d = try request("GET", "search", [("q", q), ("num", String(num)), ("start", String(start)), ("metadataToReturn", fields)])
        return (d as? J)?["hits"] as? [J] ?? []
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
            let d = try request("GET", "search", [("q", q), ("num", "0")])
            guard let o = d as? J, let n = FR.int(o["totalHits"]) else { return nil }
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
        return try request("GET", "browse", [("path", path)]) as? [J] ?? []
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

    // MARK: Writing

    func createFolder(_ path: String) throws { _ = try request("POST", "createFolder", [("path", path)]) }

    func createCollection(_ folder: String, _ name: String) throws -> String {
        let d = try request("POST", "create", [("assetPath", "\(folder)/\(name).collection")])
        guard let id = (d as? J)?["id"] else { throw FRElvisError("Elvis didn't confirm the new collection \(name).", nil, "server") }
        return FR.str(id)
    }

    func relate(_ collection: String, _ asset: String) throws {
        do {
            _ = try request("POST", "createRelation", [("relationType", "contains"), ("target1Id", collection), ("target2Id", asset)])
        } catch let e as FRElvisError {
            if !e.message.lowercased().contains("exist") { throw e }
        }
    }

    // MARK: Upload (streamed)

    private final class Upload {
        var data = Data()
        var error: Error?
        var response: HTTPURLResponse?
        let done = DispatchSemaphore(value: 0)
        var progress: ((Int64) -> Void)?
        var head: Int64 = 0
        var makeStream: (() -> InputStream?)?
    }
    private var uploads: [Int: Upload] = [:]
    private let ulock = NSLock()

    static func mime(_ name: String) -> String {
        switch FR.ext(name) {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "tif", "tiff": return "image/tiff"
        case "psd", "psb": return "image/vnd.adobe.photoshop"
        case "heic": return "image/heic"
        case "mov": return "video/quicktime"
        case "mp4", "m4v": return "video/mp4"
        case "avi": return "video/x-msvideo"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }

    static func mb(_ n: Int64) -> String { return String(format: "%.1f MB", Double(n) / 1_048_576) }

    func upload(_ path: String, folder: String, autoRename: Bool, replaceID: String?,
                progress: @escaping (Int64, Int64) -> Void, cancelled: @escaping () -> Bool, tick: () -> Void) throws -> String {
        let name = FR.base(path)
        let boundary = "----PhotoLabBoundary" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var fields: [(String, String)]
        let service: String
        if let r = replaceID {
            fields = [("id", r)]
            service = "update"
        } else {
            fields = [("folderPath", folder), ("autoRename", autoRename ? "true" : "false"),
                      ("metadataToReturn", "assetPath,filename,name,folderPath")]
            service = "create"
        }
        var head = Data()
        for (k, v) in fields { head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".data(using: .utf8)! }
        head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"Filedata\"; filename=\"\(name.replacingOccurrences(of: "\"", with: "_"))\"\r\nContent-Type: \(FRElvis.mime(name))\r\n\r\n".data(using: .utf8)!
        let tail = "\r\n--\(boundary)--\r\n".data(using: .utf8)!
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        let total = Int64(head.count) + size + Int64(tail.count)

        for attempt in 1...2 {
            var req = URLRequest(url: url(service))
            req.httpMethod = "POST"
            // alpha.164: big files get more time (Elvis answers only once it has taken the whole file in)
            req.timeoutInterval = max(FRElvis.timeout, 120 + Double(size) / 2_000_000)
            req.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            req.setValue(String(total), forHTTPHeaderField: "Content-Length")
            if let c = csrf { req.setValue(c, forHTTPHeaderField: "X-CSRF-TOKEN") }
            let up = Upload()
            up.head = Int64(head.count)
            var sent: Int64 = 0
            up.progress = { n in sent = max(0, min(size, n - up.head)); progress(sent, size) }
            up.makeStream = { FRElvis.bodyStream(head: head, file: path, tail: tail, cancelled: cancelled) }
            let task = session.uploadTask(withStreamedRequest: req)
            ulock.lock(); uploads[task.taskIdentifier] = up; ulock.unlock()
            task.resume()
            while up.done.wait(timeout: .now() + 0.3) == .timedOut {
                if cancelled() { task.cancel() }
                tick()
            }
            ulock.lock(); uploads.removeValue(forKey: task.taskIdentifier); ulock.unlock()
            if cancelled() { throw FRElvisError("Cancelled.", nil, "cancelled") }
            let status = up.response?.statusCode ?? 0
            if let e = up.error {
                // The connection dropped while the file was being sent: report what Elvis answered, if anything.
                let answer = status > 0 ? FRElvis.answerText(up.data, status) : nil
                if (status == 401 || status == 403), attempt == 1, password != nil { try relogin(); continue }
                let what = "The connection to Elvis was lost after \(FRElvis.mb(sent)) of \(FRElvis.mb(size))"
                if let a = answer {
                    throw FRElvisError("\(what) while uploading \(name). Elvis answered: HTTP \(status) \(a)", status, (status == 401 || status == 403) ? "auth" : "server")
                }
                throw FRElvisError("\(what) while uploading \(name), without saying why (\(e.localizedDescription)).", nil, "network")
            }
            let data: Any
            do {
                data = try FRElvis.parse(up.data, status)
            } catch let e as FRElvisError {
                if e.kind == "auth", attempt == 1, password != nil { try relogin(); continue }
                throw e
            }
            if status >= 400 {
                if (status == 401 || status == 403), attempt == 1, password != nil { try relogin(); continue }
                throw FRElvisError("Elvis answered HTTP \(status) while uploading \(name) (\(FRElvis.mb(size))).", status, "server")
            }
            if let r = replaceID { return r }
            guard let d = data as? J, let id = d["id"] else { throw FRElvisError("Elvis didn't confirm the upload of \(name).", nil, "server") }
            return FR.str(id)
        }
        throw FRElvisError("Elvis refused the login while uploading \(name), also after signing in again.", nil, "auth")
    }

    private static func answerText(_ body: Data, _ status: Int) -> String {
        let text = String(data: body.prefix(4000), encoding: .utf8) ?? ""
        if let d = (try? JSONSerialization.jsonObject(with: body, options: [])) as? J {
            return FR.str(d["message"] ?? d["errorname"])
        }
        return String(text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" }).joined(separator: " ").prefix(160))
    }

    /// head + the file (read in 256 KB pieces) + tail, through a bound stream pair fed by its own thread.
    private static func bodyStream(head: Data, file: String, tail: Data, cancelled: @escaping () -> Bool) -> InputStream? {
        #if os(macOS)
        var inS: InputStream?
        var outS: OutputStream?
        Stream.getBoundStreams(withBufferSize: 256 * 1024, inputStream: &inS, outputStream: &outS)
        guard let input = inS, let output = outS else { return nil }
        let t = Thread {
            output.open()
            defer { output.close() }
            func write(_ d: Data) -> Bool {
                var off = 0
                while off < d.count {
                    if cancelled() { return false }
                    let n = d.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Int in
                        output.write(p.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: off), maxLength: d.count - off)
                    }
                    if n <= 0 { return false }
                    off += n
                }
                return true
            }
            guard write(head), let h = FileHandle(forReadingAtPath: file) else { return }
            defer { h.closeFile() }
            while true {
                let chunk = h.readData(ofLength: 256 * 1024)
                if chunk.isEmpty { break }
                if !write(chunk) { return }
            }
            _ = write(tail)
        }
        t.name = "FileRouter upload"
        t.start()
        return input
        #else
        return nil
        #endif
    }

    // URLSession delegate (its own queue)
    private func up(_ t: URLSessionTask) -> Upload? { ulock.lock(); defer { ulock.unlock() }; return uploads[t.taskIdentifier] }

    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        completionHandler(up(task)?.makeStream?())
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        up(task)?.progress?(totalBytesSent)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        up(dataTask)?.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        up(dataTask)?.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let u = up(task) else { return }
        if u.response == nil { u.response = task.response as? HTTPURLResponse }
        u.error = error
        u.done.signal()
    }
}
