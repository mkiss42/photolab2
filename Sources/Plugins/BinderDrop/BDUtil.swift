// BDUtil.swift - BinderDrop plugin (alpha.56): JSON helpers with Python's meaning (the settings, state and the
// page's messages are the File Router app's JSON, read and written unchanged).

import Foundation

typealias J = [String: Any]

enum BD {
    /// Python's str() for what JSON holds; nil (None) -> "".
    static func str(_ v: Any?) -> String {
        guard let v = v, !(v is NSNull) else { return "" }
        if let s = v as? String { return s }
        if isBool(v) { return boolValue(v) ? "True" : "False" }
        if let n = v as? NSNumber {
            let d = n.doubleValue
            if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
            return "\(d)"
        }
        if let i = v as? Int { return String(i) }
        if let d = v as? Double { return "\(d)" }
        return "\(v)"
    }

    static func strip(_ s: String) -> String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func strip(_ s: String, _ chars: String) -> String { return s.trimmingCharacters(in: CharacterSet(charactersIn: chars)) }

    /// A JSON true/false (not a number).
    static func isBool(_ v: Any) -> Bool {
        if type(of: v) == Bool.self { return true }
        #if os(macOS)
        if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() }
        return false
        #else
        return String(describing: type(of: v)) == "__NSCFBoolean"
        #endif
    }

    private static func boolValue(_ v: Any) -> Bool {
        if let b = v as? Bool, type(of: v) == Bool.self { return b }
        return (v as? NSNumber)?.boolValue ?? false
    }

    static func isNumber(_ v: Any) -> Bool {
        if isBool(v) { return false }
        return v is NSNumber || v is Int || v is Double
    }

    /// Python's int(x) for a number or a numeric string, else nil.
    static func int(_ v: Any?) -> Int? {
        guard let v = v, !isBool(v) else { return nil }
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(strip(s)) }
        return nil
    }

    /// Python's truthiness.
    static func truthy(_ v: Any?) -> Bool {
        guard let v = v, !(v is NSNull) else { return false }
        if isBool(v) { return boolValue(v) }
        if let s = v as? String { return !s.isEmpty }
        if let n = v as? NSNumber { return n.doubleValue != 0 }
        if let a = v as? [Any] { return !a.isEmpty }
        if let d = v as? J { return !d.isEmpty }
        return true
    }

    /// true only for a JSON false (Python's `x is False`).
    static func isFalse(_ v: Any?) -> Bool {
        guard let v = v, isBool(v) else { return false }
        return !truthy(v)
    }

    /// Python's type(a) == type(b) for JSON values (bool, number, str, list, dict).
    static func sameKind(_ a: Any, _ b: Any) -> Bool {
        if isBool(a) || isBool(b) { return isBool(a) && isBool(b) }
        if isNumber(a) || isNumber(b) { return isNumber(a) && isNumber(b) }
        if a is String || b is String { return a is String && b is String }
        if a is [Any] || b is [Any] { return a is [Any] && b is [Any] }
        if a is J || b is J { return a is J && b is J }
        return false
    }

    static func json(_ v: Any, pretty: Bool = false) -> String {
        guard JSONSerialization.isValidJSONObject(v),
            let d = try? JSONSerialization.data(withJSONObject: v, options: pretty ? [.prettyPrinted] : []) else { return "null" }
        return String(data: d, encoding: .utf8) ?? "null"
    }

    /// A JSON string literal (for evaluateJavaScript).
    static func jsString(_ s: String) -> String {
        let j = json([s])
        return String(j.dropFirst().dropLast())
    }

    static func parse(_ text: String) -> Any? {
        guard let d = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.allowFragments])
    }

    static func shortID() -> String {
        return String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
    }

    static func ext(_ name: String) -> String {
        guard let i = name.lastIndex(of: "."), i != name.startIndex || name.count > 1 else { return "" }
        if i == name.startIndex { return String(name.dropFirst()).lowercased() }   // Python: ".xmp".rsplit -> "xmp"
        return String(name[name.index(after: i)...]).lowercased()
    }

    static func join(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b }
        return a.hasSuffix("/") ? a + b : a + "/" + b
    }

    static func base(_ p: String) -> String { return (p as NSString).lastPathComponent }
    static func dir(_ p: String) -> String { return (p as NSString).deletingLastPathComponent }

    /// os.path.normpath for absolute paths (no trailing slash, no "." parts).
    static func normpath(_ p: String) -> String {
        var out: [String] = []
        for part in p.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(String(part))
        }
        return (p.hasPrefix("/") ? "/" : "") + out.joined(separator: "/")
    }

    static func humanSize(_ b: Int64) -> String {
        var n = Double(b)
        for unit in ["B", "KB", "MB", "GB"] {
            if n < 1024 || unit == "GB" { return unit == "B" || unit == "KB" ? String(format: "%.0f %@", n, unit) : String(format: "%.1f %@", n, unit) }
            n /= 1024
        }
        return "\(b) B"
    }

    static func now(_ fmt: String, _ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = fmt
        return f.string(from: d)
    }

    /// fnmatch.fnmatchcase on already-lowercased names.
    static func fnmatch(_ name: String, _ pattern: String) -> Bool {
        return pattern.withCString { p in name.withCString { n in Foundation.fnmatch(p, n, 0) == 0 } }
    }

    /// Only ASCII in log lines (the user's rule; names never go in the log).
    static func ascii(_ s: String) -> String {
        return String(s.unicodeScalars.map { $0.isASCII && $0.value >= 32 ? Character($0) : "?" })
    }
}

/// A JSON object shared by reference (BinderDrop's records, binders and pages are changed in place).
/// Every read and write goes through one lock, so the window's commands, the watcher and the worker can
/// share them safely (the app relied on Python's interpreter lock for this).
final class D {
    static let lock = NSRecursiveLock()
    private var _v: J
    init(_ v: J) { _v = v }
    var v: J {
        get { D.lock.lock(); defer { D.lock.unlock() }; return _v }
        set { D.lock.lock(); _v = newValue; D.lock.unlock() }
    }
    subscript(_ k: String) -> Any? {
        get { D.lock.lock(); defer { D.lock.unlock() }; return _v[k] }
        set { D.lock.lock(); _v[k] = newValue; D.lock.unlock() }
    }
    func s(_ k: String) -> String { return BD.str(v[k]) }
    func i(_ k: String) -> Int { return BD.int(v[k]) ?? 0 }
    func b(_ k: String) -> Bool { return BD.truthy(v[k]) }
    func strings(_ k: String) -> [String] { return (v[k] as? [Any] ?? []).map { BD.str($0) } }
}

extension BD {
    /// os.path.splitext: ("name", ".ext") - a leading dot is not an extension.
    static func splitext(_ name: String) -> (String, String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let stem = name[..<dot]
        if stem.allSatisfy({ $0 == "." }) { return (name, "") }
        return (String(stem), String(name[dot...]))
    }

    static func exists(_ p: String) -> Bool { return !p.isEmpty && FileManager.default.fileExists(atPath: p) }

    static func isDir(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }

    static func nowISO() -> String { return now("yyyy-MM-dd'T'HH:mm:ss") }

    static func newID(_ n: Int) -> String {
        return String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(n))
    }

    /// Python re.sub with a template ("$1" for \1).
    static func sub(_ pattern: String, _ template: String, _ s: String, caseInsensitive: Bool = false) -> String {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else { return s }
        return rx.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    static func matches(_ pattern: String, _ s: String) -> Bool {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
        return rx.firstMatch(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// Python's str.strip(chars) / rstrip(chars).
    static func rstrip(_ s: String, _ chars: String) -> String {
        var out = s
        while let l = out.last, chars.contains(l) { out.removeLast() }
        return out
    }
}
