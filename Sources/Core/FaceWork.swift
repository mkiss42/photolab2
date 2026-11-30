// FaceWork.swift  (PhotoLab P22, PLAN.md section 8)
// The pieces of the Faces window that are plain logic (checked by --facetest):
// - FaceWorkList: the pictures waiting to be analysed, one worker at a time; a picture can be moved
//   to the front (clicked in the filmstrip, a screen grab), and Stop empties the list at once.
// - FaceGrab.rect: the face tool's FaceGrabber crop around a face box.
// - FacePictures.choose: one picture per RAW+JPEG pair (the JPEG: quicker to read).

import Foundation

struct FaceWorkItem {
    let id: Int
    let path: String
    let screen: Bool      // a screen grab in PhotoLab's temporary folder (removed after reading)
}

final class FaceWorkList {
    private let lock = NSLock()
    private var pending: [FaceWorkItem] = []
    private var running = false

    /// Adds items; true = no worker is running, the caller starts one (which calls next() until nil).
    func add(_ items: [FaceWorkItem], front: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if front { pending.insert(contentsOf: items, at: 0) } else { pending.append(contentsOf: items) }
        if running || pending.isEmpty { return false }
        running = true
        return true
    }

    /// The next item for the worker; nil = nothing left (the worker ends, a later add starts a new one).
    func next() -> FaceWorkItem? {
        lock.lock(); defer { lock.unlock() }
        if pending.isEmpty { running = false; return nil }
        return pending.removeFirst()
    }

    /// Move a waiting item to the front. false = it is not waiting (done, running or stopped).
    @discardableResult
    func bump(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return false }
        let it = pending.remove(at: i)
        pending.insert(it, at: 0)
        return true
    }

    /// Stop: everything still waiting is taken off (returned, so the window can mark it).
    func stop() -> [FaceWorkItem] {
        lock.lock(); defer { lock.unlock() }
        let all = pending
        pending.removeAll()
        return all
    }

    var waiting: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count
    }
}

enum FaceGrab {
    /// The face tool's crop_image_for_facegrab: the box widened by w/2.5 on each side, h/2.5 above and
    /// h/1.8 below (head and shoulders), kept inside the picture. Returns x, y, w, h (top-left origin).
    static func rect(box: [Double], width: Int, height: Int) -> [Double] {
        guard box.count >= 4 else { return [0, 0, 0, 0] }
        let w = box[2] - box[0], h = box[3] - box[1]
        let x1 = max(0, box[0] - w / 2.5), y1 = max(0, box[1] - h / 2.5)
        let x2 = min(Double(width), box[2] + w / 2.5), y2 = min(Double(height), box[3] + h / 1.8)
        return [x1.rounded(), y1.rounded(), max(0, (x2 - x1).rounded()), max(0, (y2 - y1).rounded())]
    }
}

enum FacePictures {
    /// Pictures to analyse from a selection: one per RAW+JPEG pair (the JPEG), in the selection's order.
    static func choose(_ paths: [String], isRaw: (String) -> Bool) -> [String] {
        func key(_ p: String) -> String {
            let n = Paths.lastComponent(p)
            let ext = Paths.fileExtension(n)
            let base = ext.isEmpty ? n : String(n.dropLast(ext.count + 1))
            return (Paths.parent(p) + "/" + base).lowercased()
        }
        var best: [String: String] = [:]
        for p in paths {
            let k = key(p)
            if let have = best[k] { if isRaw(have) && !isRaw(p) { best[k] = p } } else { best[k] = p }
        }
        var seen = Set<String>(), out: [String] = []
        for p in paths {
            let k = key(p)
            if !seen.contains(k), let b = best[k] { seen.insert(k); out.append(b) }
        }
        return out
    }
}

/// One picture to analyse in a folder: the file read (the JPEG of a RAW+JPEG pair) and every file
/// of the same name in that folder (RAW, JPEG, sidecar) - what gets copied or tagged with it.
struct FaceGroup {
    let primary: String
    let members: [String]
}

enum FaceWalk {
    /// Pictures under `root` (sub-folders too, hidden ones and `skip` folders left out), one group per
    /// base name and folder, sorted by path. Off the main thread (it lists folders).
    static func groups(_ root: String, skip: (String) -> Bool = { _ in false }, isRaw: (String) -> Bool,
                       isImage: (String) -> Bool, isSidecar: (String) -> Bool, stop: () -> Bool = { false }) -> [FaceGroup] {
        var out: [FaceGroup] = []
        var dirs = [root]
        while let d = dirs.popLast() {
            if stop() { break }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: d) else { continue }
            var byBase: [String: [String]] = [:]
            for n in names.sorted() where !n.hasPrefix(".") {
                let p = Paths.join(d, n)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if !skip(p) && !n.hasSuffix(".app") { dirs.append(p) }
                    continue
                }
                guard isImage(n) || isSidecar(n) else { continue }
                byBase[baseName(n, known: { isImage($0) || isSidecar($0) }).lowercased(), default: []].append(p)
            }
            for (_, files) in byBase {
                let pics = files.filter { isImage(Paths.lastComponent($0)) && !isSidecar(Paths.lastComponent($0)) }
                guard !pics.isEmpty else { continue }
                let primary = pics.first { !isRaw(Paths.lastComponent($0)) } ?? pics[0]
                out.append(FaceGroup(primary: primary, members: files.sorted()))
            }
        }
        return out.sorted { $0.primary.localizedStandardCompare($1.primary) == .orderedAscending }
    }

    /// "A.NEF.xmp" -> "A", "A.JPG" -> "A": extensions taken off while what is left is still a picture name.
    static func baseName(_ n: String, known: (String) -> Bool) -> String {
        var base = n
        while !Paths.fileExtension(base).isEmpty {
            base = String(base.dropLast(Paths.fileExtension(base).count + 1))
            if !known(base) { break }
        }
        return base
    }

    /// The face tool's name from a reference file name: "Ann_Example_02.png" -> "Ann Example"
    /// (parts that are only digits left out).
    static func nameFromFile(_ fileName: String) -> String {
        let ext = Paths.fileExtension(fileName)
        let base = ext.isEmpty ? fileName : String(fileName.dropLast(ext.count + 1))
        return base.split(separator: "_").map(String.init).filter { !$0.allSatisfy { $0.isNumber } }.joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Names typed as "Ann Example, Bob Example" (the face tool's list of names).
    static func names(_ s: String) -> [String] {
        return s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Persons Shown after adding names: the old ones kept in order, new ones added once (any case).
    static func appendPersons(_ current: [String], _ add: [String]) -> [String] {
        var out = current
        var have = Set(current.map { $0.lowercased() })
        for n in add where !have.contains(n.lowercased()) { out.append(n); have.insert(n.lowercased()) }
        return out
    }
}

enum NameMatch {
    /// People whose name fits what was typed, best first: every typed word must start a word of the
    /// name ("bill" finds "Bob Bill Smith", "bi sm" too); failing that, the text anywhere in the name.
    /// Names starting with the text come first, then by name.
    static func suggest(_ typed: String, in names: [String], limit: Int = 12) -> [String] {
        let q = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        let words = q.split(separator: " ").map(String.init)
        var scored: [(Int, String)] = []
        for n in names {
            let l = n.lowercased()
            let parts = l.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." }).map(String.init)
            let byWords = words.allSatisfy { w in parts.contains { $0.hasPrefix(w) } }
            let score: Int
            if l == q { score = 0 }
            else if l.hasPrefix(q) { score = 1 }
            else if byWords { score = 2 }
            else if l.contains(q) { score = 3 }
            else { continue }
            scored.append((score, n))
        }
        scored.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        return Array(scored.prefix(limit).map { $0.1 })
    }
}

/// Unknown faces of a job, grouped by person (Review Unknown Faces): a face joins the group whose
/// centre (the mean of its faces' vectors) is within `join` (cosine distance), else starts one.
struct FaceCluster {
    var members: [Int] = []
    var sum: [Float] = []
    var centre: [Float] = []
}

enum FaceClustering {
    static let join: Float = 0.45

    @discardableResult
    static func add(_ v: [Float], index: Int, to cs: inout [FaceCluster], join: Float = FaceClustering.join) -> Int {
        var best = -1
        var bestD: Float = 9
        for (i, c) in cs.enumerated() {
            var dot: Float = 0
            for k in 0..<min(v.count, c.centre.count) { dot += v[k] * c.centre[k] }
            let d = 1 - dot
            if d < bestD { bestD = d; best = i }
        }
        if best < 0 || bestD >= join {
            cs.append(FaceCluster(members: [index], sum: v, centre: v))
            return cs.count - 1
        }
        cs[best].members.append(index)
        for k in 0..<min(v.count, cs[best].sum.count) { cs[best].sum[k] += v[k] }
        let n = cs[best].sum.reduce(0) { $0 + $1 * $1 }.squareRoot()
        cs[best].centre = n > 0 ? cs[best].sum.map { $0 / n } : cs[best].sum
        return best
    }
}
