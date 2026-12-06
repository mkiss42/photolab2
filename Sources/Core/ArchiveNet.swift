// ArchiveNet.swift
// 1.0.0-alpha.25 Archives server mode: one Mac shares its Find Anything indexes with the other
// PhotoLabs on the office network. The searching and browsing happen on the sharing Mac; the others
// get only the result lists (and the thumbnails of the pictures they look at). Read-only.
//
// Protocol (HTTP/1.1, GET only, JSON answers, one request per connection):
//   /pl-archives/v1/hello                       {"id","name","version","indexes"}
//   /pl-archives/v1/indexes                     {"id","name","indexes":[{"key","name","root","kind","scan"}]}
//   /pl-archives/v1/list?key=K&rel=R            {"total","rows":[[id,name,size,mtime,kind],...]}
//   /pl-archives/v1/search?q=Q&key=K&rel=R      {"status","rows":[[key,dir,id,name,size,mtime,kind],...]}
//   /pl-archives/v1/thumb?key=K&id=I&size=S&mtime=M   image/jpeg (404 when there is none)
// Only the indexes shown on the sharing Mac (not hidden there, not other Macs' shares) are served.
// No Network.framework (10.13): plain BSD sockets, IPv6 + IPv4 on one port.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // Linux (tests); on macOS URLSession is in Foundation
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum ArchiveNet {
    static let defaultPort = 51843
    static let prefix = "/pl-archives/v1/"
    static let bonjourType = "_photolab-arch._tcp."

    // MARK: Query strings

    static func query(_ items: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return items.map { k, v in k + "=" + (v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }.joined(separator: "&")
    }

    static func parseQuery(_ q: String) -> [String: String] {
        var out = [String: String]()
        for part in q.split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard let k = kv.first else { continue }
            let raw = kv.count > 1 ? kv[1].replacingOccurrences(of: "+", with: " ") : ""
            out[k] = raw.removingPercentEncoding ?? raw
        }
        return out
    }
}

// MARK: - Server

final class ArchiveServer {
    static let shared = ArchiveServer()

    /// Shown to the other Macs ("On <name>").
    var serverName = "PhotoLab"
    /// Stable id of this Mac's PhotoLab (so it never lists its own share).
    var serverId = ""
    var version = ""
    var log: (String) -> Void = { _ in }
    /// alpha.26: called (on a worker thread) for each request from another Mac, except the
    /// "are you there" check - the sidebar's dot blinks while others are browsing or searching.
    var onRequest: (() -> Void)?

    private let lock = NSLock()
    private var fd: Int32 = -1
    private(set) var port = 0
    private var running = false
    private let workers = DispatchQueue(label: "photolab.archives.server", qos: .userInitiated, attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 8)        // at most 8 requests at a time
    private var served = 0

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Starts listening on `port` (0 = any free port, for tests). Returns false if the port is taken.
    @discardableResult
    func start(port wanted: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if running { return true }
        // IPv6 + IPv4 on one socket; IPv4 only where IPv6 is switched off.
        var s = ArchiveServer.makeSocket(AF_INET6)
        var v6 = true
        if s < 0 { s = ArchiveServer.makeSocket(AF_INET); v6 = false }
        if s < 0 { log("E-ARCSRV-1 no socket (errno \(errno))"); return false }
        var one: Int32 = 1, zero: Int32 = 0
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        #if canImport(Darwin)
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var ok: Int32
        if v6 {
            setsockopt(s, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &zero, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in6()
            #if canImport(Darwin)
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            #endif
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = in_port_t(UInt16(wanted).bigEndian)
            addr.sin6_addr = in6addr_any
            ok = withUnsafePointer(to: &addr) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        } else {
            var addr = sockaddr_in()
            #if canImport(Darwin)
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(wanted).bigEndian)
            addr.sin_addr = in_addr(s_addr: 0)
            ok = withUnsafePointer(to: &addr) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        if ok != 0 || listen(s, 16) != 0 {
            log("E-ARCSRV-2 port \(wanted) not available (errno \(errno))")
            close(s)
            return false
        }
        var bound = sockaddr_storage()
        var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
        _ = withUnsafeMutablePointer(to: &bound) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        port = withUnsafePointer(to: &bound) { p -> Int in
            v6 ? Int(UInt16(bigEndian: p.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_port }))
               : Int(UInt16(bigEndian: p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_port }))
        }
        fd = s
        running = true
        let t = Thread { [weak self] in self?.acceptLoop(s) }
        t.name = "photolab.archives.accept"
        t.start()
        log("Archives server: sharing on port \(port)")
        return true
    }

    private static func makeSocket(_ family: Int32) -> Int32 {
        #if canImport(Darwin)
        return socket(family, SOCK_STREAM, 0)
        #else
        return socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #endif
    }

    func stop() {
        lock.lock()
        let s = fd
        let was = running
        running = false
        fd = -1
        lock.unlock()
        if s >= 0 {
            shutdown(s, Int32(SHUT_RDWR))
            close(s)
        }
        if was { log("Archives server: stopped (\(served) requests served)") }
    }

    private func acceptLoop(_ s: Int32) {
        while true {
            let c = accept(s, nil, nil)
            if c < 0 {
                if !isRunning { return }
                if errno == EINTR { continue }
                usleep(50_000)
                continue
            }
            // Review #14 (alpha.125): never wait for ever for a free slot (slow or stuck clients).
            if slots.wait(timeout: .now() + 5) == .timedOut { close(c); continue }
            workers.async { [weak self] in
                defer { self?.slots.signal() }
                self?.handle(c)
            }
        }
    }

    private func setTimeout(_ c: Int32, _ seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private func handle(_ c: Int32) {
        defer { close(c) }
        setTimeout(c, 10)
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        // Read the request head (at most 8 KB).
        var buf = [UInt8](repeating: 0, count: 8192)
        var have = 0
        let deadline = Date().addingTimeInterval(15)     // Review #14 (alpha.125): the whole head within 15 s
        while have < buf.count && Date() < deadline {
            let room = buf.count - have
            let n = buf.withUnsafeMutableBytes { recv(c, $0.baseAddress! + have, room, 0) }
            if n <= 0 { break }
            have += n
            if have >= 4 && buf[0..<have].withUnsafeBytes({ Data($0) }).range(of: Data([13, 10, 13, 10])) != nil { break }
        }
        guard have > 0, let head = String(bytes: buf[0..<have], encoding: .utf8),
            let first = head.components(separatedBy: "\r\n").first else { return }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return }
        if parts[0] != "GET" { reply(c, 405, "application/json", Data("{\"error\":\"read-only: GET only\"}".utf8)); return }
        let target = String(parts[1])
        let path: String, q: [String: String]
        if let qm = target.firstIndex(of: "?") {
            path = String(target[..<qm])
            q = ArchiveNet.parseQuery(String(target[target.index(after: qm)...]))
        } else {
            path = target
            q = [:]
        }
        let (status, type, body) = answer(path, q)
        reply(c, status, type, body)
        lock.lock(); served += 1; lock.unlock()
        if path != ArchiveNet.prefix + "hello" { onRequest?() }
    }

    private func reply(_ c: Int32, _ status: Int, _ type: String, _ body: Data) {
        let reason = [200: "OK", 404: "Not Found", 405: "Method Not Allowed", 400: "Bad Request"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var all = Data(head.utf8)
        all.append(body)
        var sent = 0
        all.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            while sent < p.count {
                #if canImport(Darwin)
                let n = send(c, p.baseAddress! + sent, p.count - sent, 0)
                #else
                let n = send(c, p.baseAddress! + sent, p.count - sent, Int32(MSG_NOSIGNAL))
                #endif
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func json(_ obj: Any) -> (Int, String, Data) {
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{}".utf8)
        return (200, "application/json", d)
    }

    private func notFound(_ why: String) -> (Int, String, Data) {
        return (404, "application/json", Data(Arch.jsonString(["error": why]).utf8))
    }

    /// The indexes this Mac shares: the ones it shows itself (its own sources, not hidden).
    private func shared(_ key: String) -> ArchiveIndex? {
        return ArchiveCatalog.shared.visible().first { ArchiveCatalog.key($0.id) == key }
    }

    private func answer(_ path: String, _ q: [String: String]) -> (Int, String, Data) {
        guard path.hasPrefix(ArchiveNet.prefix) else { return notFound("unknown") }
        let cat = ArchiveCatalog.shared
        switch String(path.dropFirst(ArchiveNet.prefix.count)) {
        case "hello":
            return json(["id": serverId, "name": serverName, "version": version, "indexes": cat.visible().count])
        case "indexes":
            let list = cat.visible().map { ix -> [String: Any] in
                ["key": ArchiveCatalog.key(ix.id), "name": ix.name, "root": ix.rootPath, "kind": ix.kind, "scan": ix.lastScan ?? 0]
            }
            return json(["id": serverId, "name": serverName, "indexes": list])
        case "list":
            guard let ix = shared(q["key"] ?? "") else { return notFound("no such index") }
            let rel = q["rel"] ?? ""
            guard let b = (try? ix.browse(rel)) ?? nil else { return notFound("not in the index") }
            let rows: [[Any]] = b.rows.map { [$0.id, $0.name, $0.size, $0.mtime, $0.kind] }
            return json(["total": b.total, "rows": rows])
        case "search":
            let text = q["q"] ?? ""
            var scope = ArchiveCatalog.root
            if let k = q["key"], !k.isEmpty {
                guard let ix = shared(k) else { return notFound("no such index") }
                scope = cat.virtualPath(ix, q["rel"] ?? "")
            }
            let r = cat.searchRows(text, scope: scope, content: q["content"] != "0", localOnly: true)
            let rows: [[Any]] = r.rows.map { [ArchiveCatalog.key($0.0.id), $0.1.dir, $0.1.id, $0.1.name, $0.1.size, $0.1.mtime, $0.1.kind] }
            return json(["status": r.status, "rows": rows])
        case "thumb":
            guard let ix = shared(q["key"] ?? ""), let id = Int(q["id"] ?? ""), let size = Int64(q["size"] ?? ""),
                let mtime = Double(q["mtime"] ?? "") else { return notFound("bad request") }
            guard let d = ix.thumbnail(id, size: size, mtime: mtime) else { return notFound("no thumbnail") }
            return (200, "image/jpeg", d)
        default:
            return notFound("unknown")
        }
    }
}

// MARK: - Client: another Mac's shared Archives

struct ArchiveRemoteIndex {
    let key: String
    let name: String
    let root: String
    let kind: String
    let scan: Double
}

final class ArchiveRemote {
    /// Path-safe key: "@" + host-port.
    let key: String
    let host: String
    let port: Int
    private let lock = NSLock()
    private var name_: String
    private var id_ = ""
    private var indexes_: [ArchiveRemoteIndex] = []
    private var fetched = 0.0
    private var reachable_ = false
    private var thumbCache: [String: Data] = [:]
    private var thumbOrder: [String] = []

    init(host: String, port: Int, name: String) {
        self.host = host
        self.port = port
        self.name_ = name
        let safe = (host + "-" + String(port)).map { c -> Character in
            (c.isLetter || c.isNumber || c == "." || c == "-") && c.isASCII ? c : "-"
        }
        key = "@" + String(safe)
    }

    var name: String { lock.lock(); defer { lock.unlock() }; return name_ }
    var serverId: String { lock.lock(); defer { lock.unlock() }; return id_ }
    var reachable: Bool { lock.lock(); defer { lock.unlock() }; return reachable_ }
    /// The indexes as last heard (no network).
    var cachedIndexes: [ArchiveRemoteIndex] { lock.lock(); defer { lock.unlock() }; return indexes_ }

    private var base: String {
        let h = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
        return "http://\(h):\(port)" + ArchiveNet.prefix
    }

    /// One GET, waiting at most `timeout` seconds. Never call on the main thread.
    func get(_ endpoint: String, _ items: [(String, String)] = [], timeout: Double) -> (Int, Data)? {
        guard let url = URL(string: base + endpoint + (items.isEmpty ? "" : "?" + ArchiveNet.query(items))) else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "GET"
        let done = DispatchSemaphore(value: 0)
        var out: (Int, Data)?
        let task = ArchiveRemote.session.dataTask(with: req) { data, resp, _ in
            if let h = resp as? HTTPURLResponse { out = (h.statusCode, data ?? Data()) }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + timeout + 1) == .timedOut { task.cancel(); return nil }
        return out
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 15
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private func object(_ d: Data) -> [String: Any]? {
        return (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any]
    }

    /// Asks the Mac for its list of indexes (at most every 10 s unless forced). Off the main thread.
    @discardableResult
    func refresh(force: Bool = false) -> Bool {
        lock.lock()
        let fresh = !force && ArchiveIndex.mono() - fetched < 10
        lock.unlock()
        if fresh { return reachable }
        guard let (st, d) = get("indexes", timeout: 3), st == 200, let o = object(d), let list = o["indexes"] as? [[String: Any]] else {
            lock.lock(); reachable_ = false; fetched = ArchiveIndex.mono(); lock.unlock()
            return false
        }
        let ix = list.map { ArchiveRemoteIndex(key: Arch.str($0["key"]), name: Arch.str($0["name"]), root: Arch.str($0["root"]),
                                               kind: Arch.str($0["kind"]), scan: Arch.num($0["scan"]) ?? 0) }.filter { !$0.key.isEmpty }
        lock.lock()
        indexes_ = ix
        let n = Arch.str(o["name"])
        if !n.isEmpty { name_ = n }
        id_ = Arch.str(o["id"])
        reachable_ = true
        fetched = ArchiveIndex.mono()
        lock.unlock()
        return true
    }

    func index(_ key: String) -> ArchiveRemoteIndex? { return cachedIndexes.first { $0.key == key } }

    /// alpha.26: is it there and sharing? (the light "hello" - not counted as browsing on that Mac)
    func ping() -> Bool {
        guard let (st, d) = get("hello", timeout: 2), st == 200, let o = object(d) else {
            lock.lock(); reachable_ = false; lock.unlock()
            return false
        }
        lock.lock()
        let n = Arch.str(o["name"])
        if !n.isEmpty { name_ = n }
        id_ = Arch.str(o["id"])
        reachable_ = true
        lock.unlock()
        return true
    }

    /// One folder of one of its indexes.
    func list(_ ikey: String, _ rel: String) -> (rows: [ArchiveFileRow], total: Int)? {
        guard let (st, d) = get("list", [("key", ikey), ("rel", rel)], timeout: 10), st == 200, let o = object(d),
            let rows = o["rows"] as? [[Any]] else { return nil }
        let out = rows.compactMap { r -> ArchiveFileRow? in
            guard r.count >= 5, let id = Arch.num(r[0]) else { return nil }
            return ArchiveFileRow(id: Int(id), dirId: 0, name: Arch.str(r[1]), ext: Arch.extOf(Arch.str(r[1])),
                                  size: Int64(Arch.num(r[2]) ?? 0), mtime: Arch.num(r[3]) ?? 0, kind: Int(Arch.num(r[4]) ?? 0), dir: rel)
        }
        return (out, Int(Arch.num(o["total"]) ?? Double(out.count)))
    }

    /// Search on that Mac: (index key, row) pairs and its status line.
    func search(_ q: String, ikey: String, rel: String, content: Bool) -> (rows: [(String, ArchiveFileRow)], status: String)? {
        guard let (st, d) = get("search", [("q", q), ("key", ikey), ("rel", rel), ("content", content ? "1" : "0")], timeout: 20),
            st == 200, let o = object(d), let rows = o["rows"] as? [[Any]] else { return nil }
        let out = rows.compactMap { r -> (String, ArchiveFileRow)? in
            guard r.count >= 7, let id = Arch.num(r[2]) else { return nil }
            let name = Arch.str(r[3])
            return (Arch.str(r[0]), ArchiveFileRow(id: Int(id), dirId: 0, name: name, ext: Arch.extOf(name), size: Int64(Arch.num(r[4]) ?? 0),
                                                   mtime: Arch.num(r[5]) ?? 0, kind: Int(Arch.num(r[6]) ?? 0), dir: Arch.str(r[1])))
        }
        return (out, Arch.str(o["status"]))
    }

    /// A stored thumbnail (kept in memory for the last 400 asked).
    func thumbnail(_ ikey: String, id: Int, size: Int64, mtime: Double, fetch: Bool = true) -> Data? {
        let ck = "\(ikey)|\(id)|\(size)|\(mtime)"
        lock.lock()
        if let d = thumbCache[ck] { lock.unlock(); return d }
        lock.unlock()
        if !fetch { return nil }
        guard let (st, d) = get("thumb", [("key", ikey), ("id", String(id)), ("size", String(size)), ("mtime", String(mtime))], timeout: 5),
            st == 200, !d.isEmpty else { return nil }
        lock.lock()
        thumbCache[ck] = d
        thumbOrder.append(ck)
        if thumbOrder.count > 400 { thumbCache[thumbOrder.removeFirst()] = nil }
        lock.unlock()
        return d
    }
}
