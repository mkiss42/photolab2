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

/// alpha.61: a folder tree looked at again and again (Goodbye Drill's Keep watching). A round costs
/// one status check per folder; only folders whose stamp (modified + changed) moved are listed again,
/// with the bulk listing. Every `fullEvery` rounds every folder is listed again anyway, in case a
/// share reported a stale stamp. Hidden entries, `.app` packages and `skip` folders are left out.
final class FolderTreeWatch {
    let root: String
    let skip: (String) -> Bool
    var fullEvery = 12
    private var folders: [String: (stamp: [Double], entries: [FileEntry])] = [:]
    private var round = 0
    /// Folders listed in the last round (the rest came from the stamps).
    private(set) var listed = 0

    init(root: String, skip: @escaping (String) -> Bool = { _ in false }) {
        self.root = root
        self.skip = skip
    }

    /// alpha.88: `trusted` - folders whose watch (kqueue; on a share the server's change notices) has been
    /// running since before they were listed and has reported nothing: their listing is reused with no
    /// request at all. `relist` - folders a watch reported: listed again whatever their date says (a share's
    /// folder date is not to be trusted). `willList` is called just before a folder is listed (to start its
    /// watch first, so no change can fall between the listing and the watch). Other folders: as before.
    func scan(stop: () -> Bool = { false }, trusted: Set<String> = [], relist: Set<String> = [],
              willList: ((String) -> Void)? = nil) -> [String: [FileEntry]] {
        round += 1
        listed = 0
        let full = round == 1 || round % fullEvery == 0
        var out: [String: [FileEntry]] = [:]
        var dirs = [root]
        while let d = dirs.popLast() {
            if stop() { break }
            var entries: [FileEntry]
            let must = relist.contains(d)
            if !must, trusted.contains(d), let old = folders[d] {
                entries = old.entries
                out[d] = entries
                for en in entries where en.kind == .directory && !en.name.hasSuffix(".app") && !skip(en.path) { dirs.append(en.path) }
                continue
            }
            var e: Int32 = 0
            guard let st = Sys.lstatInfo(d, &e) else { continue }
            let stamp = [st.modified, st.changed]
            if !must, !full, let old = folders[d], old.stamp == stamp {
                entries = old.entries
            } else {
                willList?(d)
                let r = DirectoryReader.read(d, includeHidden: false, isCancelled: stop)
                if r.folderError != nil || r.cancelled { continue }
                entries = r.entries
                folders[d] = (stamp, entries)
                listed += 1
            }
            out[d] = entries
            for en in entries where en.kind == .directory && !en.name.hasSuffix(".app") && !skip(en.path) { dirs.append(en.path) }
        }
        if !stop() { folders = folders.filter { out[$0.key] != nil } }
        return out
    }
}

enum FaceWalk {
    /// Pictures under `root` (sub-folders too, hidden ones and `skip` folders left out), one group per
    /// base name and folder, sorted by path. Off the main thread (it lists folders). alpha.61: one
    /// bulk listing per folder (sizes and kinds included), no status check per file.
    static func groups(_ root: String, skip: @escaping (String) -> Bool = { _ in false }, isRaw: (String) -> Bool,
                       isImage: (String) -> Bool, isSidecar: (String) -> Bool, stop: () -> Bool = { false }) -> [FaceGroup] {
        let tree = FolderTreeWatch(root: root, skip: skip)
        return groups(listing: tree.scan(stop: stop), isRaw: isRaw, isImage: isImage, isSidecar: isSidecar)
    }

    /// The same from listings already made (folder -> its entries).
    static func groups(listing: [String: [FileEntry]], isRaw: (String) -> Bool, isImage: (String) -> Bool,
                       isSidecar: (String) -> Bool) -> [FaceGroup] {
        var out: [FaceGroup] = []
        for (_, entries) in listing {
            var byBase: [String: [String]] = [:]
            for e in entries where e.kind == .file && !e.name.hasPrefix(".") {
                guard isImage(e.name) || isSidecar(e.name) else { continue }
                byBase[baseName(e.name, known: { isImage($0) || isSidecar($0) }).lowercased(), default: []].append(e.path)
            }
            for (_, files) in byBase {
                let pics = files.sorted().filter { isImage(Paths.lastComponent($0)) && !isSidecar(Paths.lastComponent($0)) }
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
