// FaceDB.swift  (PhotoLab P22, PLAN.md section 8)
// The face database: people and their stored faces, in a SQLite database of PhotoLab's own
// (Application Support/PhotoLab/Faces/faces.sqlite, opened through AppFiles). The source of truth
// is the list of changes ("records", table `records`); the tables `people` and `faces` hold what
// they add up to, so opening is quick. The same records are what the lab network will send between
// PhotoLabs (P20), and what a .plfaces file (export, road database, the migration tool) holds: every
// record says which Mac made it (origin), its number there (seq) and when (hlc), so the same record
// is never applied twice.
//
// Matching (the face tool's rules): cosine distance (1 - dot of two length-1 vectors) to every
// stored face; a person's distance is that of their closest face; a match is under 0.64 (the face
// tool's tuned value). The margin over the second-best person is shown, and only used when set.

import Foundation
import CSQLite

struct FacePerson {
    let id: String
    var name: String
    var created: Double
    var deleted = false
    var mergedInto: String?
    var faceCount = 0
    /// alpha.58 (P20): the clock of the name in use; a rename with an older clock (from a Mac that
    /// was offline) is kept in the log but does not win.
    var nameHLC = ""
}

struct FaceRecord {
    let id: String
    var person: String
    let model: String
    let vector: [Float]
    var source: String = ""      // the picture it came from (name or path), "screen", "migrated"
    var box: [Float] = []
    var score: Float = 0
    var addedBy: String = ""
    var added: Double = 0
    var confirmed = true
    var deleted = false
}

struct FaceMatch {
    var person: FacePerson?
    var distance: Float          // to the best person (1 when the database is empty)
    var second: FacePerson?
    var secondDistance: Float
    var candidates: [(FacePerson, Float)]   // the 5 closest people
    var isMatch: Bool
}

final class FaceDB {
    static let matchDistance: Float = 0.64      // the face tool's value
    static let fileName = "faces.sqlite"
    static let exchangeExtension = "plfaces"
    static let formatVersion = 1

    let path: String
    let origin: String                          // this Mac's id in the records
    private let files: AppFiles?
    private let lock = NSLock()
    private(set) var people: [String: FacePerson] = [:]
    private(set) var faces: [String: FaceRecord] = [:]
    private var seen = Set<String>()            // origin:seq already applied (in memory only)
    private var h: OpaquePointer?               // the SQLite database (nil: in memory only)
    private var memRecords: [[String: Any]] = []
    private var seq = 0
    private var lastHLC: Int64 = 0
    /// Matching table: every live face's vector one after the other, and whose it is.
    private var matrix: [Float] = []
    private var owners: [String] = []
    private var dirty = true
    var margin: Float = 0                       // 0 = the face tool's rule only
    /// alpha.58 (P20): called (on the changing thread, lock held) after this Mac made a record, so the
    /// lab network can tell the other PhotoLabs.
    var onLocalChange: (() -> Void)?

    /// files nil: in memory only (tests).
    init(path: String, origin: String, files: AppFiles?) {
        self.path = path
        self.origin = origin
        self.files = files
        if let f = files, let db = f.openOwnDatabase(path) {
            h = db
            setUp()
            loadState()
            // alpha.27 kept the records in a .plfaces file next to it: taken over once.
            let old = Paths.join(Paths.parent(path), "faces.plfaces")
            if people.isEmpty, Paths.lastComponent(path) == FaceDB.fileName, Sys.exists(old), let recs = FaceDB.records(fromFile: old) {
                _ = merge(records: recs)
                Log.shared?.info("FACES took over \(recs.count) records from faces.plfaces (alpha.27)")
            }
        } else if files != nil {
            Log.shared?.warn("E-FACES-2 the face database could not be opened: \(path)")
        }
    }

    deinit { if let db = h { sqlite3_close_v2(db) } }

    // MARK: SQLite

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func exec(_ sql: String) {
        guard let db = h else { return }
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            Log.shared?.warn("E-FACES-3 \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    /// Run one statement with values (String, Double, Int, Data, nil); rows go to `row`.
    @discardableResult
    private func run(_ sql: String, _ args: [Any?] = [], row: ((OpaquePointer) -> Void)? = nil) -> Bool {
        guard let db = h else { return false }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let s = st else {
            Log.shared?.warn("E-FACES-3 \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        defer { sqlite3_finalize(s) }
        for (i, a) in args.enumerated() {
            let k = Int32(i + 1)
            switch a {
            case let v as String: sqlite3_bind_text(s, k, v, -1, FaceDB.transient)
            case let v as Double: sqlite3_bind_double(s, k, v)
            case let v as Int: sqlite3_bind_int64(s, k, Int64(v))
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(s, k, $0.baseAddress, Int32(v.count), FaceDB.transient) }
            default: sqlite3_bind_null(s, k)
            }
        }
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW { row?(s); continue }
            if rc == SQLITE_DONE { return true }
            Log.shared?.warn("E-FACES-3 \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
    }

    private static func text(_ s: OpaquePointer, _ i: Int32) -> String {
        return sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }

    private func setUp() {
        exec("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS records (origin TEXT NOT NULL, seq INTEGER NOT NULL, hlc TEXT, t TEXT, json TEXT NOT NULL,
            PRIMARY KEY (origin, seq));
        CREATE TABLE IF NOT EXISTS people (id TEXT PRIMARY KEY, name TEXT NOT NULL, created REAL, deleted INTEGER DEFAULT 0,
            merged_into TEXT);
        CREATE TABLE IF NOT EXISTS faces (id TEXT PRIMARY KEY, person TEXT NOT NULL, model TEXT, vector BLOB NOT NULL,
            source TEXT, box TEXT, score REAL, added_by TEXT, added REAL, confirmed INTEGER DEFAULT 1, deleted INTEGER DEFAULT 0);
        CREATE INDEX IF NOT EXISTS faces_person ON faces (person);
        INSERT OR IGNORE INTO meta VALUES ('format', '\(FaceDB.formatVersion)');
        """)
        // alpha.58: the name's clock (newest rename wins); added to databases made before.
        var has = false
        run("PRAGMA table_info(people)") { s in if FaceDB.text(s, 1) == "name_hlc" { has = true } }
        if !has { exec("ALTER TABLE people ADD COLUMN name_hlc TEXT") }
    }

    private func loadState() {
        run("SELECT id, name, created, deleted, merged_into, name_hlc FROM people") { s in
            let id = FaceDB.text(s, 0)
            var p = FacePerson(id: id, name: FaceDB.text(s, 1), created: sqlite3_column_double(s, 2))
            p.deleted = sqlite3_column_int(s, 3) != 0
            let m = FaceDB.text(s, 4)
            p.mergedInto = m.isEmpty ? nil : m
            p.nameHLC = FaceDB.text(s, 5)
            self.people[id] = p
        }
        run("SELECT id, person, model, vector, source, box, score, added_by, added, confirmed, deleted FROM faces") { s in
            let n = Int(sqlite3_column_bytes(s, 3))
            guard n == 512 * 4, let raw = sqlite3_column_blob(s, 3) else { return }
            let vec = FaceDB.floats(Data(bytes: raw, count: n))
            var f = FaceRecord(id: FaceDB.text(s, 0), person: FaceDB.text(s, 1), model: FaceDB.text(s, 2), vector: vec)
            f.source = FaceDB.text(s, 4)
            f.box = (try? JSONSerialization.jsonObject(with: Data(FaceDB.text(s, 5).utf8))).flatMap { $0 as? [Double] }?.map { Float($0) } ?? []
            f.score = Float(sqlite3_column_double(s, 6))
            f.addedBy = FaceDB.text(s, 7)
            f.added = sqlite3_column_double(s, 8)
            f.confirmed = sqlite3_column_int(s, 9) != 0
            f.deleted = sqlite3_column_int(s, 10) != 0
            self.faces[f.id] = f
        }
        run("SELECT MAX(seq) FROM records WHERE origin = ?", [origin]) { s in self.seq = Int(sqlite3_column_int64(s, 0)) }
        run("SELECT MAX(hlc) FROM records") { s in self.lastHLC = Int64(FaceDB.text(s, 0).prefix(16)) ?? 0 }
        dirty = true
    }

    /// The state rows for one applied record.
    private func persist(_ r: [String: Any], _ t: String) {
        guard h != nil else { return }
        switch t {
        case "person":
            if let id = r["id"] as? String, let p = people[id] {
                run("INSERT OR IGNORE INTO people (id, name, created) VALUES (?, ?, ?)", [id, p.name, p.created])
            }
        case "rename":
            if let id = r["id"] as? String, let p = people[id] { run("UPDATE people SET name = ?, name_hlc = ? WHERE id = ?", [p.name, p.nameHLC, id]) }
        case "merge":
            if let from = r["from"] as? String, let into = r["into"] as? String {
                run("UPDATE faces SET person = ? WHERE person = ?", [into, from])
                run("UPDATE people SET deleted = 1, merged_into = ? WHERE id = ?", [into, from])
            }
        case "delete-person":
            if let id = r["id"] as? String {
                run("UPDATE people SET deleted = 1 WHERE id = ?", [id])
                run("UPDATE faces SET deleted = 1 WHERE person = ?", [id])
            }
        case "face":
            if let id = r["id"] as? String, let f = faces[id] {
                let box = (try? JSONSerialization.data(withJSONObject: f.box.map { Double($0) })).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                run("INSERT OR IGNORE INTO faces (id, person, model, vector, source, box, score, added_by, added, confirmed) VALUES (?,?,?,?,?,?,?,?,?,?)",
                    [id, f.person, f.model, FaceDB.bytes(f.vector), f.source, box, Double(f.score), f.addedBy, f.added, f.confirmed ? 1 : 0])
            }
        case "delete-face":
            if let id = r["id"] as? String { run("UPDATE faces SET deleted = 1 WHERE id = ?", [id]) }
        default: break
        }
    }

    static func bytes(_ v: [Float]) -> Data {
        var le = v.map { $0.bitPattern.littleEndian }
        return Data(bytes: &le, count: le.count * 4)
    }

    static func floats(_ d: Data) -> [Float] {
        var out = [Float](repeating: 0, count: d.count / 4)
        d.withUnsafeBytes { raw in
            for i in 0..<out.count { out[i] = Float(bitPattern: UInt32(littleEndian: raw.load(fromByteOffset: i * 4, as: UInt32.self))) }
        }
        return out
    }

    // MARK: Records

    /// Hybrid logical clock: milliseconds * 1000 + a counter, never going back (16 digits).
    private func nextHLC() -> String {
        let now = Int64(Date().timeIntervalSince1970 * 1000) * 1000
        lastHLC = max(now, lastHLC + 1)
        return String(format: "%016lld", lastHLC)
    }

    /// Apply one record (from this Mac, another one, or a road file). Returns false if it was
    /// applied before.
    @discardableResult
    func apply(_ r: [String: Any]) -> Bool {
        guard let t = r["t"] as? String else { return false }
        if let o = r["o"] as? String, let s = r["seq"] as? Int {
            if h != nil {
                guard let d = try? JSONSerialization.data(withJSONObject: r, options: []), let js = String(data: d, encoding: .utf8) else { return false }
                run("INSERT OR IGNORE INTO records (origin, seq, hlc, t, json) VALUES (?, ?, ?, ?, ?)", [o, s, r["hlc"] as? String, t, js])
                if sqlite3_changes(h) == 0 { return false }      // applied before
            } else {
                let k = o + ":" + String(s)
                if seen.contains(k) { return false }
                seen.insert(k)
                memRecords.append(r)
            }
            if let hl = r["hlc"] as? String, let n = Int64(hl.prefix(16)) { lastHLC = max(lastHLC, n) }
        }
        let at = r["at"] as? Double ?? 0
        switch t {
        case "person":
            guard let id = r["id"] as? String, let name = r["name"] as? String else { return false }
            if people[id] == nil { people[id] = FacePerson(id: id, name: name, created: at) }
        case "rename":
            guard let id = r["id"] as? String, let name = r["name"] as? String else { return false }
            // Newest rename wins (hybrid logical clock), whatever order the records arrive in.
            let hl = r["hlc"] as? String ?? ""
            if let cur = people[id]?.nameHLC, !cur.isEmpty, hl <= cur { break }
            people[id]?.name = name
            people[id]?.nameHLC = hl
        case "merge":
            guard let from = r["from"] as? String, let into = r["into"] as? String, from != into else { return false }
            for (k, f) in faces where f.person == from { faces[k]?.person = into }
            people[from]?.deleted = true
            people[from]?.mergedInto = into
        case "delete-person":
            guard let id = r["id"] as? String else { return false }
            people[id]?.deleted = true
            for (k, f) in faces where f.person == id { faces[k]?.deleted = true }
        case "face":
            guard let id = r["id"] as? String, let p = r["person"] as? String, let v = r["v"] as? String,
                let vec = FaceDB.decode(v) else { return false }
            var f = FaceRecord(id: id, person: resolve(p), model: r["model"] as? String ?? FaceEngine0.model, vector: vec)
            f.source = r["src"] as? String ?? ""
            f.box = (r["box"] as? [Double] ?? []).map { Float($0) }
            f.score = Float(r["score"] as? Double ?? 0)
            f.addedBy = r["by"] as? String ?? ""
            f.added = at
            f.confirmed = r["confirmed"] as? Bool ?? true
            if faces[id] == nil { faces[id] = f }
        case "delete-face":
            guard let id = r["id"] as? String else { return false }
            faces[id]?.deleted = true
        default:
            return false
        }
        persist(r, t)
        dirty = true
        return true
    }

    /// A person merged into another one: the one they are now.
    private func resolve(_ id: String) -> String {
        var cur = id
        var n = 0
        while let m = people[cur]?.mergedInto, n < 32 { cur = m; n += 1 }
        return cur
    }

    /// Make a record, apply it, keep it in the file. Returns it.
    @discardableResult
    private func record(_ fields: [String: Any]) -> [String: Any] {
        var r = fields
        seq += 1
        r["o"] = origin
        r["seq"] = seq
        r["hlc"] = nextHLC() + "-" + origin
        if r["at"] == nil { r["at"] = Date().timeIntervalSince1970 }
        exec("BEGIN")
        apply(r)
        exec("COMMIT")
        onLocalChange?()
        return r
    }

    static func encode(_ v: [Float]) -> String {
        var le = v.map { $0.bitPattern.littleEndian }
        return Data(bytes: &le, count: le.count * 4).base64EncodedString()
    }

    static func decode(_ s: String) -> [Float]? {
        guard let d = Data(base64Encoded: s), d.count % 4 == 0, d.count > 0 else { return nil }
        let out = floats(d)
        // Length 1 (the face tool stored averages that are not).
        let n = sqrt(out.reduce(0) { $0 + $1 * $1 })
        return n > 0 ? out.map { $0 / n } : nil
    }

    // MARK: Changes (all on the calling thread; the UI calls them off the main thread)

    func person(named name: String) -> FacePerson? {
        lock.lock(); defer { lock.unlock() }
        let k = name.trimmingCharacters(in: .whitespaces).lowercased()
        return people.values.first { !$0.deleted && $0.name.lowercased() == k }
    }

    /// The person of that name (made when there is none).
    func personID(for name: String) -> String {
        if let p = person(named: name) { return p.id }
        lock.lock(); defer { lock.unlock() }
        let id = UUID().uuidString
        record(["t": "person", "id": id, "name": name.trimmingCharacters(in: .whitespaces)])
        return id
    }

    /// Store a face for a person. Every face is kept on its own (no averaging), with where it came from.
    @discardableResult
    func addFace(person name: String, vector: [Float], source: String, box: [Float] = [], score: Float = 0,
                 by: String = NSUserName(), confirmed: Bool = true, model: String = FaceEngine0.model) -> String {
        let pid = personID(for: name)
        lock.lock(); defer { lock.unlock() }
        let id = UUID().uuidString
        record(["t": "face", "id": id, "person": pid, "model": model, "v": FaceDB.encode(vector), "src": source,
                "box": box.map { Double($0) }, "score": Double(score), "by": by, "confirmed": confirmed])
        return id
    }

    func renamePerson(_ id: String, to name: String) {
        lock.lock(); defer { lock.unlock() }
        record(["t": "rename", "id": id, "name": name.trimmingCharacters(in: .whitespaces)])
    }

    func merge(_ from: String, into: String) {
        lock.lock(); defer { lock.unlock() }
        record(["t": "merge", "from": from, "into": into])
    }

    func deletePerson(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        record(["t": "delete-person", "id": id])
    }

    func deleteFace(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        record(["t": "delete-face", "id": id])
    }

    /// Apply records from elsewhere (a road file, another PhotoLab) and keep the new ones here.
    /// Returns how many were new.
    func merge(records: [[String: Any]]) -> Int {
        lock.lock(); defer { lock.unlock() }
        var n = 0
        exec("BEGIN")
        for r in records where apply(r) { n += 1 }
        exec("COMMIT")
        return n
    }

    // MARK: Lab network (P20)

    /// The newest record number seen from every Mac (origin -> seq).
    func heads() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: Int] = [:]
        if h != nil {
            run("SELECT origin, MAX(seq) FROM records GROUP BY origin") { s in out[FaceDB.text(s, 0)] = Int(sqlite3_column_int64(s, 1)) }
        } else {
            for r in memRecords { if let o = r["o"] as? String, let q = r["seq"] as? Int { out[o] = max(out[o] ?? 0, q) } }
        }
        return out
    }

    /// The records another Mac has not seen (it has `have`: origin -> newest seq), oldest first per
    /// Mac, at most `limit`. Only Macs with something new are looked up (the primary key's index).
    func records(after have: [String: Int], limit: Int) -> (records: [[String: Any]], more: Bool) {
        let mine = heads()
        lock.lock(); defer { lock.unlock() }
        var out: [[String: Any]] = []
        var more = false
        for (o, top) in mine.sorted(by: { $0.key < $1.key }) where top > (have[o] ?? 0) {
            let room = limit - out.count
            if room <= 0 { more = true; break }
            let from = have[o] ?? 0
            if h != nil {
                run("SELECT json FROM records WHERE origin = ? AND seq > ? ORDER BY seq LIMIT ?", [o, from, room + 1]) { s in
                    if let r = (try? JSONSerialization.jsonObject(with: Data(FaceDB.text(s, 0).utf8))) as? [String: Any] { out.append(r) }
                }
            } else {
                out += memRecords.filter { ($0["o"] as? String) == o && ($0["seq"] as? Int ?? 0) > from }
                    .sorted { ($0["seq"] as? Int ?? 0) < ($1["seq"] as? Int ?? 0) }.prefix(room + 1)
            }
            if out.count > limit { out.removeLast(out.count - limit); more = true; break }
        }
        return (out, more)
    }

    /// Two Macs that named the same new person at the same time made two people of one name: all
    /// but the one with the smallest id are merged into it. Every Mac picks the same one, so they
    /// agree. Returns how many were merged.
    @discardableResult
    func mergeSameNames() -> Int {
        lock.lock(); defer { lock.unlock() }
        var groups: [String: [String]] = [:]
        for p in people.values where !p.deleted { groups[p.name.lowercased(), default: []].append(p.id) }
        var n = 0
        for (_, ids) in groups where ids.count > 1 {
            let keep = ids.min()!
            for id in ids where id != keep {
                record(["t": "merge", "from": id, "into": keep])
                n += 1
            }
        }
        return n
    }

    static func records(fromFile path: String) -> [[String: Any]]? {
        guard let t = try? String(contentsOfFile: path, encoding: .utf8), t.hasPrefix("{\"photolab-faces\"") else { return nil }
        return t.split(separator: "\n").dropFirst().compactMap { l in
            l.data(using: .utf8).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        }
    }

    // MARK: Matching

    var livePeople: [FacePerson] {
        lock.lock(); defer { lock.unlock() }
        var counts: [String: Int] = [:]
        for f in faces.values where !f.deleted { counts[f.person, default: 0] += 1 }
        return people.values.filter { !$0.deleted }.map { p in var q = p; q.faceCount = counts[p.id] ?? 0; return q }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var liveFaceCount: Int {
        lock.lock(); defer { lock.unlock() }
        return faces.values.filter { !$0.deleted }.count
    }

    private func rebuild() {
        matrix = []
        owners = []
        for f in faces.values where !f.deleted && f.vector.count == 512 && people[f.person]?.deleted == false {
            matrix += f.vector
            owners.append(f.person)
        }
        dirty = false
    }

    func match(_ v: [Float]) -> FaceMatch { return match(v, only: nil) }

    /// only: the face compared with these people alone (the face tool's find_name; "only these names").
    func match(_ v: [Float], only: Set<String>?) -> FaceMatch {
        lock.lock(); defer { lock.unlock() }
        if dirty { rebuild() }
        var best: [String: Float] = [:]
        let n = owners.count
        if v.count == 512 {
            matrix.withUnsafeBufferPointer { m in
                for i in 0..<n {
                    if let only = only, !only.contains(owners[i]) { continue }
                    var dot: Float = 0
                    let base = i * 512
                    for j in 0..<512 { dot += m[base + j] * v[j] }
                    let d = 1 - dot
                    let o = owners[i]
                    if d < (best[o] ?? 9) { best[o] = d }
                }
            }
        }
        let ranked = best.sorted { $0.value < $1.value }.prefix(5).compactMap { e in people[e.key].map { ($0, e.value) } }
        let first = ranked.first, second = ranked.dropFirst().first
        let d1 = first?.1 ?? 1, d2 = second?.1 ?? 1
        let ok = first != nil && d1 < FaceDB.matchDistance && (margin <= 0 || d2 - d1 >= margin)
        return FaceMatch(person: first?.0, distance: d1, second: second?.0, secondDistance: d2, candidates: ranked, isMatch: ok)
    }

    /// The whole database as one .plfaces file (a road database to take along, or to give the lab).
    func exportText() -> String {
        lock.lock(); defer { lock.unlock() }
        var out = "{\"photolab-faces\":\(FaceDB.formatVersion),\"exported\":\(Date().timeIntervalSince1970)}\n"
        if h != nil {
            run("SELECT json FROM records ORDER BY hlc, origin, seq") { s in out += FaceDB.text(s, 0) + "\n" }
        } else {
            for r in memRecords {
                if let d = try? JSONSerialization.data(withJSONObject: r, options: []), let t = String(data: d, encoding: .utf8) { out += t + "\n" }
            }
        }
        return out
    }
}

/// The model name in records (Core cannot see the Darwin engine).
enum FaceEngine0 {
    static let model = "w600k_r50"
}
