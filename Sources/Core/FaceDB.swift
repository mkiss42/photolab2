// FaceDB.swift  (PhotoLab P22, PLAN.md section 8)
// The face database: people and their stored faces, kept as a list of changes ("records") in one
// file of PhotoLab's own (Application Support/PhotoLab/Faces/faces.plfaces, one JSON object per
// line, written by AppFiles - no database server, nothing on a share). The state is what the
// records add up to. The same records are what the lab network will send between PhotoLabs
// (P20) and what a road database is merged home with: every record says which Mac made it
// (origin), its number there (seq) and when (hlc), so the same record is never applied twice.
//
// Matching (the face tool's rules): cosine distance (1 - dot of two length-1 vectors) to every
// stored face; a person's distance is that of their closest face; a match is under 0.64 (the face
// tool's tuned value). The margin over the second-best person is shown, and only used when set.

import Foundation

struct FacePerson {
    let id: String
    var name: String
    var created: Double
    var deleted = false
    var mergedInto: String?
    var faceCount = 0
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
    static let fileName = "faces.plfaces"
    static let formatVersion = 1

    let path: String
    let origin: String                          // this Mac's id in the records
    private let files: AppFiles?
    private let lock = NSLock()
    private(set) var people: [String: FacePerson] = [:]
    private(set) var faces: [String: FaceRecord] = [:]
    private var seen = Set<String>()            // origin:seq already applied
    private var seq = 0
    private var lastHLC: Int64 = 0
    /// Matching table: every live face's vector one after the other, and whose it is.
    private var matrix: [Float] = []
    private var owners: [String] = []
    private var dirty = true
    var margin: Float = 0                       // 0 = the face tool's rule only

    /// files nil: in memory only (tests).
    init(path: String, origin: String, files: AppFiles?) {
        self.path = path
        self.origin = origin
        self.files = files
        if let t = try? String(contentsOfFile: path, encoding: .utf8) { load(t) }
    }

    // MARK: Records

    private func load(_ text: String) {
        for line in text.split(separator: "\n") where line.hasPrefix("{") {
            guard let d = line.data(using: .utf8), let r = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
            apply(r)
            if (r["o"] as? String) == origin, let s = r["seq"] as? Int { seq = max(seq, s) }
            if let h = r["hlc"] as? String, let n = Int64(h.prefix(16)) { lastHLC = max(lastHLC, n) }
        }
        dirty = true
    }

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
            let k = o + ":" + String(s)
            if seen.contains(k) { return false }
            seen.insert(k)
        }
        let at = r["at"] as? Double ?? 0
        switch t {
        case "person":
            guard let id = r["id"] as? String, let name = r["name"] as? String else { return false }
            if people[id] == nil { people[id] = FacePerson(id: id, name: name, created: at) }
        case "rename":
            guard let id = r["id"] as? String, let name = r["name"] as? String else { return false }
            people[id]?.name = name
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
        apply(r)
        if let files = files, let d = try? JSONSerialization.data(withJSONObject: r, options: []), let s = String(data: d, encoding: .utf8) {
            if !Sys.exists(path) {
                _ = files.appendText("{\"photolab-faces\":\(FaceDB.formatVersion),\"created\":\(Date().timeIntervalSince1970)}\n", to: path)
            }
            _ = files.appendText(s + "\n", to: path)
        }
        return r
    }

    static func encode(_ v: [Float]) -> String {
        var le = v.map { $0.bitPattern.littleEndian }
        return Data(bytes: &le, count: le.count * 4).base64EncodedString()
    }

    static func decode(_ s: String) -> [Float]? {
        guard let d = Data(base64Encoded: s), d.count % 4 == 0, d.count > 0 else { return nil }
        var out = [Float](repeating: 0, count: d.count / 4)
        d.withUnsafeBytes { raw in
            for i in 0..<out.count {
                out[i] = Float(bitPattern: UInt32(littleEndian: raw.load(fromByteOffset: i * 4, as: UInt32.self)))
            }
        }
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
        for r in records where apply(r) {
            n += 1
            if let files = files, let d = try? JSONSerialization.data(withJSONObject: r, options: []), let s = String(data: d, encoding: .utf8) {
                if !Sys.exists(path) { _ = files.appendText("{\"photolab-faces\":\(FaceDB.formatVersion)}\n", to: path) }
                _ = files.appendText(s + "\n", to: path)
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

    func match(_ v: [Float]) -> FaceMatch {
        lock.lock(); defer { lock.unlock() }
        if dirty { rebuild() }
        var best: [String: Float] = [:]
        let n = owners.count
        if v.count == 512 {
            matrix.withUnsafeBufferPointer { m in
                for i in 0..<n {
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

    /// The whole database as one file (a road database to take along, or to give the lab).
    func exportText() -> String {
        lock.lock(); defer { lock.unlock() }
        var out = "{\"photolab-faces\":\(FaceDB.formatVersion),\"exported\":\(Date().timeIntervalSince1970)}\n"
        if let t = try? String(contentsOfFile: path, encoding: .utf8) {
            for l in t.split(separator: "\n").dropFirst() { out += l + "\n" }
        }
        return out
    }
}

/// The model name in records (Core cannot see the Darwin engine).
enum FaceEngine0 {
    static let model = "w600k_r50"
}
