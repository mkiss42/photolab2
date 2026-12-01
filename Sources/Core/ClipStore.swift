// ClipStore.swift  (PhotoLab P25: semantic search)
// What each picture looks like to CLIP (512 numbers), remembered per Mac so a folder is described once:
// SQLite in PhotoLab's caches folder (opened through AppFiles.openOwnDatabase), keyed by path, valid
// while the picture's size and date stay the same. Loaded per folder (one query). A cache: it can be
// thrown away at any time and is made again from the thumbnails.

import Foundation
import CSQLite

final class ClipStore {
    static let model = "clip-vit-b32"          // vectors of another model never mix with these

    private var h: OpaquePointer?
    private let lock = NSLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init?(path: String, files: AppFiles) {
        guard let db = files.openOwnDatabase(path) else { return nil }
        h = db
        sqlite3_exec(db, """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS vec (path TEXT PRIMARY KEY, folder TEXT NOT NULL, size INTEGER NOT NULL,
            mtime REAL NOT NULL, model TEXT NOT NULL, v BLOB NOT NULL);
        CREATE INDEX IF NOT EXISTS vec_folder ON vec(folder);
        """, nil, nil, nil)
    }

    deinit { if let db = h { sqlite3_close_v2(db) } }

    static func blob(_ v: [Float]) -> Data { return v.withUnsafeBufferPointer { Data(buffer: $0) } }

    static func vector(_ d: Data) -> [Float]? {
        guard d.count == 512 * 4 else { return nil }
        return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// The vectors of one folder's pictures still valid for (size, date): path -> vector.
    func vectors(folder: String, valid: [String: (Int64, Double)]) -> [String: [Float]] {
        lock.lock(); defer { lock.unlock() }
        guard let db = h else { return [:] }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT path, size, mtime, v FROM vec WHERE folder = ? AND model = ?", -1, &st, nil) == SQLITE_OK,
            let s = st else { return [:] }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, folder, -1, ClipStore.transient)
        sqlite3_bind_text(s, 2, ClipStore.model, -1, ClipStore.transient)
        var out: [String: [Float]] = [:]
        while sqlite3_step(s) == SQLITE_ROW {
            guard let c = sqlite3_column_text(s, 0) else { continue }
            let p = String(cString: c)
            guard let want = valid[p], want.0 == sqlite3_column_int64(s, 1), abs(want.1 - sqlite3_column_double(s, 2)) < 0.000_001 else { continue }
            let n = Int(sqlite3_column_bytes(s, 3))
            guard n == 512 * 4, let b = sqlite3_column_blob(s, 3) else { continue }
            if let v = ClipStore.vector(Data(bytes: b, count: n)) { out[p] = v }
        }
        return out
    }

    /// Every vector of one folder with the stamp it was made for: path -> (size, date, vector).
    /// For answering another Mac, which compares the stamps itself (SMB rounds dates).
    func all(folder: String) -> [String: (Int64, Double, [Float])] {
        lock.lock(); defer { lock.unlock() }
        guard let db = h else { return [:] }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT path, size, mtime, v FROM vec WHERE folder = ? AND model = ?", -1, &st, nil) == SQLITE_OK,
            let s = st else { return [:] }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, folder, -1, ClipStore.transient)
        sqlite3_bind_text(s, 2, ClipStore.model, -1, ClipStore.transient)
        var out: [String: (Int64, Double, [Float])] = [:]
        while sqlite3_step(s) == SQLITE_ROW {
            guard let c = sqlite3_column_text(s, 0) else { continue }
            let n = Int(sqlite3_column_bytes(s, 3))
            guard n == 512 * 4, let b = sqlite3_column_blob(s, 3), let v = ClipStore.vector(Data(bytes: b, count: n)) else { continue }
            out[String(cString: c)] = (sqlite3_column_int64(s, 1), sqlite3_column_double(s, 2), v)
        }
        return out
    }

    func put(_ path: String, size: Int64, modified: Double, vector: [Float]) {
        guard vector.count == 512 else { return }
        lock.lock(); defer { lock.unlock() }
        guard let db = h else { return }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO vec (path, folder, size, mtime, model, v) VALUES (?, ?, ?, ?, ?, ?)",
                                 -1, &st, nil) == SQLITE_OK, let s = st else { return }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, path, -1, ClipStore.transient)
        sqlite3_bind_text(s, 2, Paths.parent(path), -1, ClipStore.transient)
        sqlite3_bind_int64(s, 3, size)
        sqlite3_bind_double(s, 4, modified)
        sqlite3_bind_text(s, 5, ClipStore.model, -1, ClipStore.transient)
        let d = ClipStore.blob(vector)
        _ = d.withUnsafeBytes { sqlite3_bind_blob(s, 6, $0.baseAddress, Int32(d.count), ClipStore.transient) }
        if sqlite3_step(s) != SQLITE_DONE { Log.shared?.warn("E-CLIP-1 \(String(cString: sqlite3_errmsg(db)))") }
    }

    /// Clear All Disposable Caches.
    func clear() {
        lock.lock(); defer { lock.unlock() }
        if let db = h { sqlite3_exec(db, "DELETE FROM vec", nil, nil, nil) }
    }

    /// Cosine of two length-1 vectors.
    static func score(_ a: [Float], _ b: [Float]) -> Float {
        var s: Float = 0
        for i in 0..<min(a.count, b.count) { s += a[i] * b[i] }
        return s
    }

    /// The best `top` of `scores` (path -> score), best first; ties by path.
    static func best(_ scores: [String: Float], top: Int) -> [(String, Float)] {
        let sorted = scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return Array(sorted.prefix(top))
    }
}
