// ArchiveDB.swift
// 1.0.0-alpha.22 Archives: a READ-ONLY SQLite connection to Find Anything's index files.
//
// Find Anything's indexes use FTS5 trigram tables, which the SQLite in macOS 10.13 cannot read, so
// PhotoLab carries its own SQLite (Vendor/SQLite, the same 3.54.1 Find Anything 2.1 is built with).
//
// Read-only by construction - this is the only way the app opens a database file:
//  - every file is opened with SQLITE_OPEN_READONLY, and `PRAGMA query_only=1` refuses any change
//    even if a statement tried;
//  - a file that cannot be opened that way (a locked volume, a folder without write access for the
//    WAL helper files) is opened as "immutable" - still read-only;
//  - tools/check_mutations.sh fails the build if a write-capable open flag appears anywhere.
// Opening a WAL-mode index read-only while Find Anything is scanning it is safe: SQLite gives the
// reader a consistent snapshot and new scans show up on the next query.

import Foundation
import CSQLite

struct ArchiveDBError: Error, CustomStringConvertible {
    let code: Int32
    let message: String
    var description: String { return "SQLite \(code): \(message)" }
}

private let SQL_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Values a query can be given.
enum ArchiveArg {
    case int(Int64)
    case real(Double)
    case text(String)
    case null
}

protocol ArchiveBindable { var archiveArg: ArchiveArg { get } }
extension Int: ArchiveBindable { var archiveArg: ArchiveArg { return .int(Int64(self)) } }
extension Int64: ArchiveBindable { var archiveArg: ArchiveArg { return .int(self) } }
extension Double: ArchiveBindable { var archiveArg: ArchiveArg { return .real(self) } }
extension String: ArchiveBindable { var archiveArg: ArchiveArg { return .text(self) } }

/// One result row (valid only inside the callback that receives it).
final class ArchiveRow {
    fileprivate let st: OpaquePointer
    fileprivate init(_ st: OpaquePointer) { self.st = st }
    func isNull(_ i: Int) -> Bool { return sqlite3_column_type(st, Int32(i)) == SQLITE_NULL }
    func int(_ i: Int) -> Int { return Int(sqlite3_column_int64(st, Int32(i))) }
    func int64(_ i: Int) -> Int64 { return sqlite3_column_int64(st, Int32(i)) }
    func double(_ i: Int) -> Double { return sqlite3_column_double(st, Int32(i)) }
    func optInt(_ i: Int) -> Int? { return isNull(i) ? nil : int(i) }
    func optDouble(_ i: Int) -> Double? { return isNull(i) ? nil : double(i) }
    func string(_ i: Int) -> String {
        guard let p = sqlite3_column_text(st, Int32(i)) else { return "" }
        let n = Int(sqlite3_column_bytes(st, Int32(i)))
        return String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
    }
    func optString(_ i: Int) -> String? { return isNull(i) ? nil : string(i) }
    func data(_ i: Int) -> Data? {
        guard let p = sqlite3_column_blob(st, Int32(i)) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(st, Int32(i))))
    }
}

final class ArchiveDB {
    private var h: OpaquePointer?
    let path: String
    /// True when the file had to be opened as immutable (it must not change while open).
    private(set) var immutable = false

    /// Opens `path` read-only. Never creates the file, never changes it.
    init(path: String) throws {
        self.path = path
        var p: OpaquePointer?
        var rc = sqlite3_open_v2(path, &p, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        if rc == SQLITE_OK, let db = p, ArchiveDB.probe(db) {
            h = db
        } else {
            if p != nil { sqlite3_close_v2(p) }
            p = nil
            // Read-only media / no write access for the WAL helper files: immutable (still read-only).
            let enc = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            rc = sqlite3_open_v2("file:" + enc + "?mode=ro&immutable=1", &p,
                                 SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI, nil)
            if rc != SQLITE_OK || p == nil || !ArchiveDB.probe(p!) {
                let msg = p != nil ? String(cString: sqlite3_errmsg(p)) : "cannot open"
                if p != nil { sqlite3_close_v2(p) }
                throw ArchiveDBError(code: rc, message: msg)
            }
            h = p
            immutable = true
        }
        sqlite3_busy_timeout(h, 5000)
        try exec("PRAGMA query_only=1")
    }

    /// The file is really readable as a database (opening alone is lazy).
    private static func probe(_ db: OpaquePointer) -> Bool {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sqlite_master", -1, &st, nil) == SQLITE_OK, st != nil else { return false }
        defer { sqlite3_finalize(st) }
        let rc = sqlite3_step(st)
        return rc == SQLITE_ROW
    }

    deinit { close() }

    func close() {
        if let p = h { sqlite3_close_v2(p) }
        h = nil
    }

    private func error(_ rc: Int32) -> ArchiveDBError {
        let msg = h != nil ? String(cString: sqlite3_errmsg(h)) : "closed"
        return ArchiveDBError(code: rc, message: msg)
    }

    /// Runs one statement without results (only PRAGMAs are used: the connection refuses changes).
    func exec(_ sql: String) throws {
        guard let db = h else { throw ArchiveDBError(code: SQLITE_MISUSE, message: "closed") }
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        if rc != SQLITE_OK { throw error(rc) }
    }

    /// Runs a query; `fn` is called for each row, return false to stop.
    func each(_ sql: String, _ args: [ArchiveBindable] = [], _ fn: (ArchiveRow) throws -> Bool) throws {
        guard let db = h else { throw ArchiveDBError(code: SQLITE_MISUSE, message: "closed") }
        var stp: OpaquePointer?
        let rc0 = sqlite3_prepare_v2(db, sql, -1, &stp, nil)
        guard rc0 == SQLITE_OK, let st = stp else { throw error(rc0) }
        defer { sqlite3_finalize(st) }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            var rc: Int32 = SQLITE_OK
            switch a.archiveArg {
            case .int(let v): rc = sqlite3_bind_int64(st, idx, v)
            case .real(let v): rc = sqlite3_bind_double(st, idx, v)
            case .text(let v): rc = sqlite3_bind_text(st, idx, v, -1, SQL_TRANSIENT)
            case .null: rc = sqlite3_bind_null(st, idx)
            }
            if rc != SQLITE_OK { throw error(rc) }
        }
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_ROW {
                if try !fn(ArchiveRow(st)) { break }
                continue
            }
            if rc == SQLITE_DONE { break }
            throw error(rc)
        }
    }

    func rows<T>(_ sql: String, _ args: [ArchiveBindable] = [], _ map: (ArchiveRow) throws -> T) throws -> [T] {
        var out = [T]()
        try each(sql, args) { r in out.append(try map(r)); return true }
        return out
    }

    func first<T>(_ sql: String, _ args: [ArchiveBindable] = [], _ map: (ArchiveRow) throws -> T) throws -> T? {
        var out: T?
        try each(sql, args) { r in out = try map(r); return false }
        return out
    }

    func scalarInt(_ sql: String, _ args: [ArchiveBindable] = []) throws -> Int {
        return try first(sql, args) { $0.int(0) } ?? 0
    }

    func tableNames() -> Set<String> {
        return Set((try? rows("SELECT name FROM sqlite_master WHERE type IN ('table','view')") { $0.string(0) }) ?? [])
    }

    static var version: String { return String(cString: sqlite3_libversion()) }
}

func archivePlaceholders(_ n: Int) -> String {
    return Array(repeating: "?", count: n).joined(separator: ",")
}
