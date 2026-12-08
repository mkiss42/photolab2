// APUtil.swift - Approved plugin: small helpers (JSON values, paths, checksums, volumes). Read-only.

import Foundation
import CommonCrypto

typealias J = [String: Any]

struct APError: Error, CustomStringConvertible {
    let message: String
    init(_ m: String) { message = m }
    var description: String { return message }
}

enum AP {
    // MARK: values

    static func str(_ v: Any?) -> String {
        switch v {
        case nil, is NSNull: return ""
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return "\(v!)"
        }
    }
    static func int(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s.trimmingCharacters(in: .whitespaces)) ?? Double(s).map { Int($0) } }
        return nil
    }
    static func i64(_ v: Any?) -> Int64? {
        if let n = v as? NSNumber { return n.int64Value }
        if let s = v as? String { return Int64(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    static func dbl(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    static func truthy(_ v: Any?) -> Bool {
        switch v {
        case nil, is NSNull: return false
        case let b as Bool: return b
        case let n as NSNumber: return n.doubleValue != 0
        case let s as String: return !s.isEmpty && !["0", "false", "no"].contains(s.lowercased())
        case let a as [Any]: return !a.isEmpty
        case let d as J: return !d.isEmpty
        default: return true
        }
    }
    static func strs(_ v: Any?) -> [String] { return (v as? [Any] ?? []).map { str($0) } }
    static func strip(_ s: String) -> String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// NSNull for a missing value (JSON null).
    static func orNull(_ v: Any?) -> Any { return v ?? NSNull() }
    static func isNull(_ v: Any?) -> Bool { return v == nil || v is NSNull }

    // MARK: JSON

    static func json(_ v: Any, pretty: Bool = false) -> String {
        guard JSONSerialization.isValidJSONObject(v) || v is J || v is [Any],
            let d = try? JSONSerialization.data(withJSONObject: sanitize(v), options: pretty ? [.prettyPrinted] : []) else { return "null" }
        return String(data: d, encoding: .utf8) ?? "null"
    }
    /// Only JSON types (NaN / infinite numbers become null).
    static func sanitize(_ v: Any) -> Any {
        switch v {
        case let d as J: var o = J(); for (k, x) in d { o[k] = sanitize(x) }; return o
        case let a as [Any]: return a.map { sanitize($0) }
        case let n as NSNumber:
            if CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isNaN || n.doubleValue.isInfinite { return NSNull() }
            return n
        case is String, is NSNull: return v
        default: return "\(v)"
        }
    }
    static func parse(_ s: String) -> Any? {
        guard let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.allowFragments])
    }
    static func jsString(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s], options: []), var t = String(data: d, encoding: .utf8) else { return "\"\"" }
        t.removeFirst(); t.removeLast()
        return t.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
    /// A deep copy through JSON (records handed to the page are never shared with the engine).
    static func copy(_ v: J) -> J { return parse(json(v)) as? J ?? v }

    // MARK: time and ids

    static func now() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }
    static func today() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
    static func parseTime(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: s)
    }
    static func newID(_ prefix: String) -> String {
        return prefix + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }
    static func ascii(_ s: String) -> String {
        return String(s.unicodeScalars.map { $0.isASCII && $0.value >= 32 ? Character($0) : "?" })
    }
    static func humanBytes(_ n: Int64) -> String {
        let u = ["bytes", "KB", "MB", "GB", "TB"]
        var v = Double(n), i = 0
        while v >= 1024 && i < u.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(n) bytes" : String(format: v >= 100 ? "%.0f %@" : "%.1f %@", v, u[i])
    }

    // MARK: paths

    static func join(_ a: String, _ b: String) -> String { return (a as NSString).appendingPathComponent(b) }
    static func base(_ p: String) -> String { return (p as NSString).lastPathComponent }
    static func dir(_ p: String) -> String { return (p as NSString).deletingLastPathComponent }
    static func ext(_ p: String) -> String { return (p as NSString).pathExtension.lowercased() }
    static func stem(_ name: String) -> String { return (name as NSString).deletingPathExtension }
    /// The extension with its dot ("" when none), as Python's splitext.
    static func dotExt(_ name: String) -> String { let e = (name as NSString).pathExtension; return e.isEmpty ? "" : "." + e }
    static func norm(_ s: String) -> String { return s.precomposedStringWithCanonicalMapping.lowercased() }
    static func realPath(_ p: String) -> String { return (p as NSString).resolvingSymlinksInPath }
    static func expand(_ p: String) -> String { return (p as NSString).expandingTildeInPath }
    static func isInside(_ p: String, _ root: String) -> Bool { return p == root || p.hasPrefix(root.hasSuffix("/") ? root : root + "/") }

    // MARK: the file system (reading only)

    struct Info {
        let size: Int64, mtime: Double, btime: Double, dev: Int64, ino: UInt64, uid: UInt32, isFile: Bool, isDir: Bool, isLink: Bool
    }
    static func lstat(_ p: String) -> Info? {
        var st = Darwin.stat()
        guard Darwin.lstat(p, &st) == 0 else { return nil }
        let m = st.st_mode & S_IFMT
        func t(_ ts: timespec) -> Double { return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9 }
        return Info(size: Int64(st.st_size), mtime: t(st.st_mtimespec), btime: t(st.st_birthtimespec), dev: Int64(st.st_dev),
                    ino: UInt64(st.st_ino), uid: st.st_uid, isFile: m == S_IFREG, isDir: m == S_IFDIR, isLink: m == S_IFLNK)
    }
    static func exists(_ p: String) -> Bool { return lstat(p) != nil }
    static func isDir(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }
    static func isFile(_ p: String) -> Bool { return lstat(p)?.isFile == true }
    static func owner(_ uid: UInt32) -> String {
        guard let pw = getpwuid(uid) else { return "\(uid)" }
        return String(cString: pw.pointee.pw_name)
    }
    /// The volume a path is on (its device), following the path to the nearest existing folder.
    static func device(_ p: String) -> Int64? {
        var cur = p
        while !cur.isEmpty {
            var st = Darwin.stat()
            if Darwin.stat(cur, &st) == 0 { return Int64(st.st_dev) }
            if cur == "/" { break }
            cur = dir(cur)
        }
        return nil
    }
    static func sameVolume(_ a: String, _ b: String) -> Bool {
        guard let x = device(a), let y = device(b) else { return false }
        return x == y
    }
    /// smbfs / afpfs / nfs / webdav: a network share.
    static func isNetwork(_ p: String) -> Bool {
        var s = statfs()
        guard statfs(p, &s) == 0 else { return false }
        let name = withUnsafePointer(to: &s.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) } }
        return ["smbfs", "afpfs", "nfs", "webdav", "cifs"].contains(name)
    }
    static func mountPoint(_ p: String) -> String {
        var s = statfs()
        guard statfs(p, &s) == 0 else { return "" }
        return withUnsafePointer(to: &s.f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
    }
    static func freeSpace(_ p: String) -> Int64? {
        var s = statfs()
        guard statfs(p, &s) == 0 else { return nil }
        return Int64(s.f_bavail) * Int64(s.f_bsize)
    }
    static func totalSpace(_ p: String) -> Int64? {
        var s = statfs()
        guard statfs(p, &s) == 0 else { return nil }
        return Int64(s.f_blocks) * Int64(s.f_bsize)
    }
    static func canWrite(_ p: String) -> Bool { return access(p, W_OK) == 0 }

    /// SHA-256 of a file, read in 4 MB pieces. progress(done, total); nil when it can't be read or was stopped.
    static func sha256(_ path: String, progress: ((Int64, Int64) -> Void)? = nil, cancelled: (() -> Bool)? = nil) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { h.closeFile() }
        let total = lstat(path)?.size ?? 0
        var ctx = CC_SHA256_CTX()
        CC_SHA256_Init(&ctx)
        var done: Int64 = 0
        while true {
            if cancelled?() == true { return nil }
            let d: Data = autoreleasepool { h.readData(ofLength: 4 << 20) }
            if d.isEmpty { break }
            d.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Void in _ = CC_SHA256_Update(&ctx, p.baseAddress, CC_LONG(d.count)) }
            done += Int64(d.count)
            progress?(done, total)
        }
        var out = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&out, &ctx)
        return out.map { String(format: "%02x", $0) }.joined()
    }
    static func sha256(_ data: Data) -> String {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Void in _ = CC_SHA256(p.baseAddress, CC_LONG(data.count), &out) }
        return out.map { String(format: "%02x", $0) }.joined()
    }
    static func sha1Short(_ s: String) -> String {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        let d = Data(s.utf8)
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Void in _ = CC_SHA1(p.baseAddress, CC_LONG(d.count), &out) }
        return out.map { String(format: "%02x", $0) }.joined()
    }
}

/// SHA-256 fed in pieces.
struct APSHA {
    private var ctx = CC_SHA256_CTX()
    init() { CC_SHA256_Init(&ctx) }
    mutating func update(_ d: Data) {
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Void in _ = CC_SHA256_Update(&ctx, p.baseAddress, CC_LONG(d.count)) }
    }
    mutating func final() -> String {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&out, &ctx)
        return out.map { String(format: "%02x", $0) }.joined()
    }
}

/// A value shared between threads.
final class APLocked<T> {
    private let lock = NSLock()
    private var v: T
    init(_ value: T) { v = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
