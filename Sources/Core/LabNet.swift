// LabNet.swift  (PhotoLab P20, PLAN.md section 7, docs/PROTOCOL.md section 1)
// The lab network's wire: PhotoLab <-> PhotoLab over TCP on the subnet. Platform-independent
// (POSIX sockets, GCD), so it is tested on Linux too.
//
// One short connection per request (nothing stays open, nothing to reconnect):
//   server -> client  frame {hello: {protocol, id, name, nonce}}
//   client -> server  frame {hello: {...its own...}, proof: HMAC(lab code, server nonce + client id),
//                            method, params}
//   server -> client  frame {proof: HMAC(lab code, client nonce + server id), result} or {error}
// A frame is a 4-byte big-endian length and that much JSON (at most 16 MiB). Nothing is answered
// before the client proved it knows the lab code, and the client trusts no answer the server did not
// prove; the code itself never crosses the network. Peers with another protocol are refused with
// {error: "protocol"} and listed, not used.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - SHA-256 and HMAC (FIPS 180-4, RFC 2104; checked against their test vectors)

enum LabHash {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    static func sha256(_ data: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var m = data
        let bits = UInt64(data.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in (0..<8).reversed() { m.append(UInt8((bits >> (UInt64(i) * 8)) & 0xff)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { return (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: m.count, by: 64) {
            for i in 0..<16 {
                let b = chunk + i * 4
                w[i] = UInt32(m[b]) << 24 | UInt32(m[b + 1]) << 16 | UInt32(m[b + 2]) << 8 | UInt32(m[b + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ S1 &+ ch &+ k[i] &+ w[i]
                let S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = S0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }
        var out: [UInt8] = []
        for v in h { out += [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }
        return out
    }

    static func hmac(key: [UInt8], _ message: [UInt8]) -> [UInt8] {
        var k = key.count > 64 ? sha256(key) : key
        k += [UInt8](repeating: 0, count: 64 - k.count)
        let inner = sha256(k.map { $0 ^ 0x36 } + message)
        return sha256(k.map { $0 ^ 0x5c } + inner)
    }

    static func hex(_ b: [UInt8]) -> String { return b.map { String(format: "%02x", $0) }.joined() }

    /// The proof one side gives: HMAC(lab code, the other side's nonce + its own id), hex.
    static func proof(code: String, nonce: String, id: String) -> String {
        return hex(hmac(key: Array(code.utf8), Array((nonce + "|" + id).utf8)))
    }

    /// Same length and same bytes, without stopping at the first difference.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var d: UInt8 = 0
        for i in 0..<x.count { d |= x[i] ^ y[i] }
        return d == 0
    }

    static func nonce() -> String {
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { b[i] = UInt8.random(in: 0...255) }
        return hex(b)
    }
}

// MARK: - Frames and sockets

enum LabWire {
    static let protocolVersion = 1
    static let defaultPort = 51844
    static let bonjourType = "_photolab._tcp."
    static let maxFrame = 16 << 20

    static func makeSocket(_ family: Int32) -> Int32 {
        #if canImport(Darwin)
        return socket(family, SOCK_STREAM, 0)
        #else
        return socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #endif
    }

    static func setTimeout(_ s: Int32, _ seconds: Double) {
        var tv = timeval()
        tv.tv_sec = Int(seconds)
        tv.tv_usec = suseconds_t((seconds - Double(Int(seconds))) * 1_000_000)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    private static func sendAll(_ s: Int32, _ d: [UInt8]) -> Bool {
        var sent = 0
        while sent < d.count {
            let n = d.withUnsafeBytes { p -> Int in
                #if canImport(Darwin)
                return send(s, p.baseAddress! + sent, d.count - sent, 0)
                #else
                return send(s, p.baseAddress! + sent, d.count - sent, Int32(MSG_NOSIGNAL))
                #endif
            }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }

    /// Review #14 (alpha.125): a whole frame must arrive within this time (each read already has its own
    /// time limit, but a sender trickling a byte at a time could otherwise hold a request slot for ever).
    static var frameDeadline: TimeInterval = 60

    private static func recvAll(_ s: Int32, _ count: Int, until deadline: Date) -> [UInt8]? {
        // Review #14: the buffer grows as bytes arrive (a stated size is not trusted before they come).
        var b: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: max(1, min(count, 65536)))
        while b.count < count {
            let want = min(chunk.count, count - b.count)
            let n = chunk.withUnsafeMutableBytes { recv(s, $0.baseAddress!, want, 0) }
            if n <= 0 { return nil }
            b.append(contentsOf: chunk[0..<n])
            if b.count < count && Date() > deadline { return nil }
        }
        return b
    }

    static func write(_ s: Int32, _ obj: [String: Any]) -> Bool {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: []), d.count <= maxFrame else { return false }
        let n = UInt32(d.count)
        return sendAll(s, [UInt8(n >> 24), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)] + [UInt8](d))
    }

    static func read(_ s: Int32) -> [String: Any]? {
        let deadline = Date().addingTimeInterval(frameDeadline)
        guard let head = recvAll(s, 4, until: deadline) else { return nil }
        let n = Int(head[0]) << 24 | Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
        guard n > 0, n <= maxFrame, let body = recvAll(s, n, until: deadline) else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any]
    }

    /// "10.0.4.21" / "fe80::1" for an accepted connection's address ("" if unknown).
    static func numericHost(_ a: sockaddr_storage, _ len: socklen_t) -> String {
        var a = a
        var host = [CChar](repeating: 0, count: 1025)   // NI_MAXHOST
        let rc = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) }
        }
        guard rc == 0 else { return "" }
        var s = String(cString: host)
        if s.hasPrefix("::ffff:") && s.contains(".") { s = String(s.dropFirst(7)) }       // IPv4 through the IPv6 socket
        return s
    }

    /// "host" or "host:port" (IPv6 as "[addr]:port") as typed in -> host and port.
    static func parseTyped(_ t: String) -> (host: String, port: Int)? {
        let s = t.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !s.contains(" "), !s.contains("/") else { return nil }
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            let h = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            if rest.isEmpty { return (h, defaultPort) }
            guard rest.hasPrefix(":"), let p = Int(rest.dropFirst()), p > 0, p < 65536 else { return nil }
            return (h, p)
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let p = Int(parts[1]), p > 0, p < 65536, !parts[0].isEmpty else { return nil }
            return (String(parts[0]), p)
        }
        return (s, defaultPort)          // a name, an IPv4 address or a bare IPv6 address
    }

    /// Connects with a time limit (a Mac that is off must not hold anyone up). -1 on failure.
    static func connect(host: String, port: Int, timeout: Double) -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return -1 }
        defer { freeaddrinfo(first) }
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            defer { ai = a.pointee.ai_next }
            let s = makeSocket(a.pointee.ai_family)
            if s < 0 { continue }
            let flags = fcntl(s, F_GETFL, 0)
            _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
            var rc = Glue.connect(s, a.pointee.ai_addr, a.pointee.ai_addrlen)
            if rc != 0 && errno == EINPROGRESS {
                var p = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
                if poll(&p, 1, Int32(timeout * 1000)) == 1 {
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len)
                    rc = err == 0 ? 0 : -1
                } else {
                    rc = -1
                }
            }
            if rc == 0 {
                _ = fcntl(s, F_SETFL, flags)
                setTimeout(s, timeout)
                return s
            }
            close(s)
        }
        return -1
    }

    private enum Glue {
        static func connect(_ s: Int32, _ a: UnsafeMutablePointer<sockaddr>?, _ l: socklen_t) -> Int32 {
            #if canImport(Darwin)
            return Darwin.connect(s, a, l)
            #else
            return Glibc.connect(s, a, l)
            #endif
        }
    }
}

/// Who this PhotoLab is on the lab network.
struct LabIdentity {
    var id: String
    var name: String
    var code: String
    /// The port this Mac listens on (0 = not listening); told in the hello so a Mac on another subnet
    /// that was asked can ask back without being typed in itself.
    var port = 0
}

// MARK: - Server

final class LabServer {
    /// Answers one request from a peer that proved the code: (method, params, peer id, peer name)
    /// -> result. Runs on a worker thread.
    var handler: (String, [String: Any], String, String) -> [String: Any]? = { _, _, _, _ in nil }
    var log: (String) -> Void = { _ in }
    /// A peer proved the code: (id, name, its address as seen here, the port it listens on or 0).
    /// Worker thread.
    var onPeer: (String, String, String, Int) -> Void = { _, _, _, _ in }

    private let lock = NSLock()
    private var identity: LabIdentity
    private var fd: Int32 = -1
    private(set) var port = 0
    private var running = false
    private let workers = DispatchQueue(label: "photolab.lab.server", qos: .utility, attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 4)          // at most 4 requests at a time
    private(set) var refused = 0

    init(identity: LabIdentity) { self.identity = identity }

    func update(_ i: LabIdentity) { lock.lock(); identity = i; lock.unlock() }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Listens on `wanted` (0 = any free port). False if the port is taken.
    @discardableResult
    func start(port wanted: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if running { return true }
        var s = LabWire.makeSocket(AF_INET6)
        let v6 = s >= 0
        if !v6 { s = LabWire.makeSocket(AF_INET) }
        if s < 0 { log("E-LAB-1 no socket (errno \(errno))"); return false }
        var one: Int32 = 1, zero: Int32 = 0
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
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
            log("E-LAB-2 port \(wanted) not available (errno \(errno))")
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
        t.name = "photolab.lab.accept"
        t.start()
        log("LAB network: listening on port \(port)")
        return true
    }

    func stop() {
        lock.lock()
        let s = fd, was = running
        running = false
        fd = -1
        lock.unlock()
        if s >= 0 { shutdown(s, Int32(SHUT_RDWR)); close(s) }
        if was { log("LAB network: stopped") }
    }

    private func acceptLoop(_ s: Int32) {
        while true {
            var from = sockaddr_storage()
            var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let c = withUnsafeMutablePointer(to: &from) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(s, $0, &fromLen) } }
            if c < 0 {
                if !isRunning { return }
                if errno == EINTR { continue }
                usleep(50_000)
                continue
            }
            if slots.wait(timeout: .now() + 2) == .timedOut { close(c); continue }   // busy: the peer tries later
            let addr = LabWire.numericHost(from, fromLen)
            workers.async { [weak self] in
                defer { self?.slots.signal() }
                self?.serve(c, from: addr)
            }
        }
    }

    private func serve(_ c: Int32, from addr: String) {
        defer { close(c) }
        LabWire.setTimeout(c, 5)
        lock.lock(); let me = identity; lock.unlock()
        let nonce = LabHash.nonce()
        guard LabWire.write(c, ["hello": ["protocol": LabWire.protocolVersion, "id": me.id, "name": me.name, "nonce": nonce]]),
            let req = LabWire.read(c), let hello = req["hello"] as? [String: Any] else { return }
        let pid = hello["id"] as? String ?? "", pname = hello["name"] as? String ?? ""
        guard (hello["protocol"] as? Int) == LabWire.protocolVersion else {
            _ = LabWire.write(c, ["error": "protocol", "protocol": LabWire.protocolVersion])
            return
        }
        guard !me.code.isEmpty, !pid.isEmpty, pid != me.id,
            LabHash.same(req["proof"] as? String ?? "", LabHash.proof(code: me.code, nonce: nonce, id: pid)) else {
            lock.lock(); refused += 1; let n = refused; lock.unlock()
            if n <= 3 || n % 100 == 0 { log("W-LAB-1 a request without the lab code was refused (\(n) so far)") }
            _ = LabWire.write(c, ["error": "code"])
            return
        }
        if !addr.isEmpty { onPeer(pid, pname, addr, hello["port"] as? Int ?? 0) }
        let method = req["method"] as? String ?? ""
        let params = req["params"] as? [String: Any] ?? [:]
        let back = LabHash.proof(code: me.code, nonce: hello["nonce"] as? String ?? "", id: me.id)
        if let result = handler(method, params, pid, pname) {
            _ = LabWire.write(c, ["proof": back, "result": result])
        } else {
            _ = LabWire.write(c, ["proof": back, "error": "unknown method"])
        }
    }
}

// MARK: - Client

enum LabCall {
    case ok([String: Any], peerID: String, peerName: String)
    case failed(String)       // "unreachable", "code", "protocol", "proof", "unknown method", ...
}

enum LabClient {
    /// One request to a peer (blocking; never call on the main thread).
    static func call(host: String, port: Int, me: LabIdentity, method: String, params: [String: Any] = [:],
                     timeout: Double = 5) -> LabCall {
        let s = LabWire.connect(host: host, port: port, timeout: min(timeout, 3))
        guard s >= 0 else { return .failed("unreachable") }
        defer { close(s) }
        LabWire.setTimeout(s, timeout)
        guard let first = LabWire.read(s), let hello = first["hello"] as? [String: Any] else { return .failed("no hello") }
        guard (hello["protocol"] as? Int) == LabWire.protocolVersion else { return .failed("protocol") }
        let sid = hello["id"] as? String ?? "", sname = hello["name"] as? String ?? ""
        let nonce = LabHash.nonce()
        let req: [String: Any] = [
            "hello": ["protocol": LabWire.protocolVersion, "id": me.id, "name": me.name, "nonce": nonce, "port": me.port],
            "proof": LabHash.proof(code: me.code, nonce: hello["nonce"] as? String ?? "", id: me.id),
            "method": method, "params": params]
        guard LabWire.write(s, req), let ans = LabWire.read(s) else { return .failed("no answer") }
        if let e = ans["error"] as? String, ans["proof"] == nil { return .failed(e) }
        guard LabHash.same(ans["proof"] as? String ?? "", LabHash.proof(code: me.code, nonce: nonce, id: sid)) else { return .failed("proof") }
        if let e = ans["error"] as? String { return .failed(e) }
        return .ok(ans["result"] as? [String: Any] ?? [:], peerID: sid, peerName: sname)
    }
}

// MARK: - Shares: the same folder on two Macs

/// A path on a share, said so another Mac can find it under its own mount: the server, the share
/// (with the folder the share was mounted at, if deeper) and the rest of the path.
struct LabSharePath: Equatable {
    var host: String
    var share: String          // "Shoots" or "Shoots/2026" when mounted deeper
    var rel: String            // below the mount, "" for the mount itself

    var dict: [String: Any] { return ["host": host, "share": share, "rel": rel] }

    init(host: String, share: String, rel: String) { self.host = host; self.share = share; self.rel = rel }

    init?(_ d: [String: Any]) {
        guard let h = d["host"] as? String, let s = d["share"] as? String, let r = d["rel"] as? String,
            !s.isEmpty, LabSharePath.plain(s), LabSharePath.plain(r) else { return nil }
        self.init(host: h, share: s, rel: r)
    }

    /// Review #13 (alpha.125): a share or a path below it from another Mac: relative, no "." or ".." parts,
    /// no empty parts - so it can never lead outside the share it names.
    static func plain(_ s: String) -> Bool {
        if s.isEmpty { return true }
        if s.hasPrefix("/") { return false }
        return !s.components(separatedBy: "/").contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    /// The server and share path a mounted volume came from (its mount-table source first, then its
    /// reconnect address).
    static func origin(of v: VolumeRecord) -> (host: String, share: String)? {
        if let src = v.source, src.hasPrefix("//") {
            let parts = src.dropFirst(2).split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                let sh = (parts[1].removingPercentEncoding ?? parts[1]).split(separator: "/").joined(separator: "/")
                if !sh.isEmpty { return (ShareMatch.bareHost(parts[0]), sh) }
            }
        }
        if let u = v.remountURL, let a = NetworkAddress.parse(u), let sh = a.share { return (ShareMatch.bareHost(a.host), sh) }
        return nil
    }

    /// A local path on a network share -> how another Mac can find it. nil for local disks.
    static func from(_ path: String, volumes: [VolumeRecord]) -> LabSharePath? {
        let root = VolumeRegistry.volumeRoot(path)
        guard root != "/", let v = volumes.first(where: { $0.path == root && !$0.isLocal }), let o = origin(of: v) else { return nil }
        let rel = path == root ? "" : String(path.dropFirst(root.count + 1))
        return LabSharePath(host: o.host, share: o.share, rel: rel)
    }

    /// This Mac's path for it: the volume mounted from the same server and share (or a folder of it,
    /// or a share it is inside); by the share alone only when exactly one volume has it, since two
    /// Macs may name the same server differently (name / address).
    func local(volumes: [VolumeRecord]) -> String? {
        let full = rel.isEmpty ? share : share + "/" + rel
        func place(_ v: VolumeRecord, _ vs: String) -> String? {
            let a = vs.lowercased(), f = full.lowercased()
            if f == a { return v.path }
            if f.hasPrefix(a + "/") { return v.path + "/" + String(full.dropFirst(vs.count + 1)) }
            return nil
        }
        let shares = volumes.filter { !$0.isLocal && !$0.isRoot }.compactMap { v -> (VolumeRecord, String, String)? in
            guard let o = LabSharePath.origin(of: v) else { return nil }
            return (v, o.host, o.share)
        }
        let h = ShareMatch.bareHost(host)
        for (v, vh, vs) in shares where vh == h { if let p = place(v, vs) { return p } }
        let byShare = shares.compactMap { place($0.0, $0.2) }
        return byShare.count == 1 ? byShare[0] : nil
    }
}
