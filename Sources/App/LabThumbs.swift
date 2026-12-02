// LabThumbs.swift  (PhotoLab P20, lab network: shared thumbnails)
// A contact sheet on a share asks the other PhotoLabs for the thumbnails it does not have yet, before
// making them from the share: a picture's thumbnail is read from the file server once per lab, not
// once per Mac.
//  1. "thumbs.have" to every Mac at once (names, sizes, dates; at most 1 s): which do you hold?
//  2. "thumbs.get" from the Mac holding the most (then the next), 150 at a time, stored in this Mac's
//     own thumbnail cache.
//  3. Thumbnails nobody has are made from the share as before. A thumbnail being made waits for its
//     folder's answer only briefly (1.2 s for step 1, then up to 3 s for its own picture).
// A Mac answers only from its own thumbnail cache: it never reads the share for another Mac (that
// would move the load, not save it). Same size or a bigger one, never smaller.

import Foundation

final class LabThumbs {
    static let shared = LabThumbs()

    static let buckets = [256, 512, 768, 1024]
    private static let chunk = 150
    private static let maxAnswerBytes = 6 << 20

    private final class Folder {
        let started = Date()
        var asked = false                     // step 1 answered (or given up)
        var expected = Set<String>()          // local paths another Mac is sending
        var done = false
    }

    private let cond = NSCondition()
    private var folders: [String: Folder] = [:]

    // MARK: Asking (this Mac)

    /// A contact sheet is about to make thumbnails for `entries` at `px` (main thread; returns at once).
    func prepare(_ entries: [FileEntry], px: Int) {
        let lab = LabNetwork.shared
        guard lab.isOn, App.thumbs != nil, let first = entries.first(where: { $0.kind == .file }) else { return }
        let peers = lab.thumbPeers()
        guard !peers.isEmpty else { return }
        let folder = Paths.parent(first.path)
        guard let sp = LabSharePath.from(folder, volumes: VolumeRegistry.shared.volumes) else { return }    // local disks: nothing to save
        cond.lock()
        if folders[folder] != nil { cond.unlock(); return }
        let state = Folder()
        folders[folder] = state
        cond.unlock()
        let me = lab.identity
        DispatchQueue.global(qos: .userInitiated).async {
            self.fetch(folder: folder, sp: sp, entries: entries, px: px, peers: peers, me: me, state: state)
            self.cond.lock()
            state.done = true
            state.asked = true
            state.expected = []
            if self.folders[folder] === state { self.folders[folder] = nil }
            self.cond.broadcast()
            self.cond.unlock()
        }
    }

    // MARK: Background pass (alpha.77, P3)

    /// Who to ask, taken on the main thread when a background pass starts (nil: nobody to ask).
    func askContext() -> (peers: [(host: String, port: Int)], me: LabIdentity)? {
        let lab = LabNetwork.shared
        guard lab.isOn, App.thumbs != nil else { return nil }
        let peers = lab.thumbPeers()
        return peers.isEmpty ? nil : (peers, lab.identity)
    }

    /// The background pass asks the other Macs for one batch before reading the share for it (worker
    /// thread; waits for the answer). The folder's first ask (prepare) is let finish first, so nothing is
    /// asked for twice. Pictures on local disks are not asked for. Returns how many arrived.
    func fetchNow(_ entries: [FileEntry], px: Int, peers: [(host: String, port: Int)], me: LabIdentity,
                  cancelled: () -> Bool) -> Int {
        var byFolder: [String: [FileEntry]] = [:]
        for e in entries where e.kind == .file { byFolder[Paths.parent(e.path), default: []].append(e) }
        var got = 0
        for (folder, list) in byFolder {
            guard let sp = LabSharePath.from(folder, volumes: VolumeRegistry.shared.volumes) else { continue }
            let limit = Date().addingTimeInterval(30)
            cond.lock()
            while let st = folders[folder], !st.done, Date() < limit, !cancelled() {
                _ = cond.wait(until: Date().addingTimeInterval(0.5))
            }
            cond.unlock()
            if cancelled() { return got }
            got += fetch(folder: folder, sp: sp, entries: list, px: px, peers: peers, me: me, state: Folder())
        }
        return got
    }

    @discardableResult
    private func fetch(folder: String, sp: LabSharePath, entries: [FileEntry], px: Int,
                       peers: [(host: String, port: Int)], me: LabIdentity, state: Folder) -> Int {
        guard let store = App.thumbs else { return 0 }
        let want = Array(entries.filter {
            $0.kind == .file && $0.path.hasPrefix(folder + "/") && !$0.name.contains("/")
                && ThumbTrack.hasThumbnail($0.name)
                && !store.has(path: $0.path + "|\(px)", size: $0.size, modified: $0.modified)
        }.prefix(5000))
        let items = want.map { e -> [Any] in [e.name, Double(e.size), e.modified] }
        if items.isEmpty { return 0 }
        // 1. Who holds what (all Macs at once, short).
        var held = [[Int: Int]](repeating: [:], count: peers.count)    // per Mac: item -> px it holds
        let heldLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: peers.count) { i in
            if case .ok(let r, _, _) = LabClient.call(host: peers[i].host, port: peers[i].port, me: me, method: "thumbs.have",
                                                       params: ["folder": sp.dict, "px": px, "items": items], timeout: 1.0) {
                var h: [Int: Int] = [:]
                for pair in r["have"] as? [[Int]] ?? [] where pair.count == 2 && pair[0] >= 0 && pair[0] < items.count { h[pair[0]] = pair[1] }
                heldLock.lock(); held[i] = h; heldLock.unlock()
            }
        }
        // Each picture from one Mac: the one holding the most first.
        var plan: [Int: [(Int, Int)]] = [:]
        var taken = Set<Int>()
        for i in held.indices.sorted(by: { held[$0].count > held[$1].count }) {
            for (item, p) in held[i].sorted(by: { $0.key < $1.key }) where !taken.contains(item) {
                taken.insert(item)
                plan[i, default: []].append((item, p))
            }
        }
        cond.lock()
        state.asked = true
        state.expected = Set(taken.map { want[$0].path })
        cond.broadcast()
        cond.unlock()
        if taken.isEmpty { return 0 }
        // 2. Fetch, Macs in parallel, 150 at a time each.
        let order = Array(plan.keys)
        var got = 0
        let gotLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: order.count) { k in
            let i = order[k]
            let list = plan[i] ?? []
            var at = 0
            while at < list.count {
                let part = Array(list[at..<min(at + LabThumbs.chunk, list.count)])
                at += LabThumbs.chunk
                let ask = part.map { (item, p) -> [Any] in items[item] + [p] }
                guard case .ok(let r, _, _) = LabClient.call(host: peers[i].host, port: peers[i].port, me: me, method: "thumbs.get",
                                                             params: ["folder": sp.dict, "items": ask], timeout: 10) else { break }
                var stored: [String] = []
                for t in r["thumbs"] as? [[Any]] ?? [] {
                    guard t.count == 2, let j = t[0] as? Int, j >= 0, j < part.count, let b = t[1] as? String,
                        let d = Data(base64Encoded: b), d.count > 2, d.count < 4 << 20 else { continue }
                    let e = want[part[j].0]
                    store.put(d, path: e.path + "|\(px)", size: e.size, modified: e.modified)
                    stored.append(e.path)
                }
                gotLock.lock(); got += stored.count; gotLock.unlock()
                cond.lock()
                for p in stored { state.expected.remove(p) }
                cond.broadcast()
                cond.unlock()
                if stored.isEmpty { break }      // that Mac has nothing more for us: the rest are made here
            }
        }
        App.log.info("LAB thumbs: \(got) of \(items.count) from other Macs (no share reads for those)")
        return got
    }

    /// Before making a thumbnail from the share (any thread): if its folder is being asked about,
    /// wait briefly for the answer. Returns at once otherwise.
    func waitFor(_ path: String) {
        let folder = Paths.parent(path)
        cond.lock()
        defer { cond.unlock() }
        guard let st = folders[folder] else { return }
        let ownLimit = Date().addingTimeInterval(3)
        while !st.done {
            if !st.asked {
                let until = st.started.addingTimeInterval(1.2)
                if Date() >= until { return }
                _ = cond.wait(until: until)
                continue
            }
            if !st.expected.contains(path) || Date() >= ownLimit { return }
            _ = cond.wait(until: min(ownLimit, Date().addingTimeInterval(0.25)))
        }
    }

    // MARK: Answering (another Mac asks; worker thread)

    /// Local cache only; never the share.
    func answer(_ method: String, _ params: [String: Any], store: PreviewCache?, volumes: [VolumeRecord],
                served: [ServedShare] = [], workers: Int = 1,
                make: (String, Int, Int64, Double) -> Data? = LabThumbs.makeHere) -> [String: Any]? {
        guard let store = store, let fd = params["folder"] as? [String: Any], let sp = LabSharePath(fd) else {
            return method.hasPrefix("thumbs.") ? ["have": [], "thumbs": []] : nil
        }
        // Server mode: a folder this Mac shares - its thumbnails are made here from its own disk.
        if let here = ServedShares.local(sp, in: served) {
            return serve(method, params, folder: here, workers: workers, make: make)
        }
        guard let folder = sp.local(volumes: volumes) else { return ["have": [], "thumbs": []] }
        func item(_ a: [Any]) -> (path: String, size: Int64, modified: Double)? {
            guard a.count >= 3, let n = a[0] as? String, !n.isEmpty, !n.contains("/"), n != "..",
                let s = (a[1] as? NSNumber)?.int64Value, let m = (a[2] as? NSNumber)?.doubleValue else { return nil }
            return (folder + "/" + n, s, m)
        }
        switch method {
        case "thumbs.have":
            let px = params["px"] as? Int ?? 256
            let sizes = LabThumbs.buckets.filter { $0 >= px }
            var have: [[Int]] = []
            for (i, a) in (params["items"] as? [[Any]] ?? []).prefix(5000).enumerated() {
                guard let it = item(a) else { continue }
                if let p = sizes.first(where: { store.has(path: it.path + "|\($0)", size: it.size, modified: it.modified) }) { have.append([i, p]) }
            }
            return ["have": have]
        case "thumbs.get":
            var out: [[Any]] = []
            var bytes = 0
            for (i, a) in (params["items"] as? [[Any]] ?? []).prefix(LabThumbs.chunk).enumerated() {
                guard let it = item(a), a.count >= 4, let p = a[3] as? Int, LabThumbs.buckets.contains(p),
                    let d = store.get(path: it.path + "|\(p)", size: it.size, modified: it.modified) else { continue }
                if bytes + d.count > LabThumbs.maxAnswerBytes { break }
                bytes += d.count
                out.append([i, d.base64EncodedString()])
            }
            return ["thumbs": out]
        default:
            return nil
        }
    }

    // MARK: Server mode (P21)

    /// Pictures made for others at once, over all requests (set from the server-mode share).
    private static var slots = DispatchSemaphore(value: 1)
    private static var slotCount = 1
    private static let slotLock = NSLock()

    private static func setSlots(_ n: Int) {
        slotLock.lock(); defer { slotLock.unlock() }
        if n != slotCount { slots = DispatchSemaphore(value: n); slotCount = n }
    }

    /// The thumbnail of a picture on this Mac's own disk, from this Mac's cache or made now (JPEG).
    static func makeHere(_ path: String, _ px: Int, _ size: Int64, _ modified: Double) -> Data? {
        guard let store = App.thumbs else { return nil }
        if let d = store.get(path: path + "|\(px)", size: size, modified: modified) { return d }
        _ = ImageMeta.thumbnail(path: path, maxPixels: px, size: size, modified: modified)
        return store.get(path: path + "|\(px)", size: size, modified: modified)
    }

    private func serve(_ method: String, _ params: [String: Any], folder: String, workers: Int,
                       make: (String, Int, Int64, Double) -> Data?) -> [String: Any] {
        // The file here must be the one the other Mac sees (same size; date within SMB's rounding).
        func here(_ a: [Any]) -> (path: String, size: Int64, modified: Double)? {
            guard a.count >= 3, let n = a[0] as? String, !n.isEmpty, !n.contains("/"), n != "..",
                let s = (a[1] as? NSNumber)?.int64Value, let m = (a[2] as? NSNumber)?.doubleValue else { return nil }
            let p = folder + "/" + n
            var e: Int32 = 0
            guard let st = Sys.lstatInfo(p, &e), !st.isDirectory,
                ServedShares.sameFile(size: s, modified: m, size: st.size, modified: st.modified) else { return nil }
            return (p, st.size, st.modified)
        }
        if method == "thumbs.have" {
            let px = params["px"] as? Int ?? 256
            let p = LabThumbs.buckets.first { $0 >= px } ?? 1024
            var have: [[Int]] = []
            for (i, a) in (params["items"] as? [[Any]] ?? []).prefix(5000).enumerated() where here(a) != nil { have.append([i, p]) }
            return ["have": have]
        }
        guard method == "thumbs.get" else { return [:] }
        LabThumbs.setSlots(max(1, workers))
        let items = Array((params["items"] as? [[Any]] ?? []).prefix(LabThumbs.chunk))
        let deadline = Date().addingTimeInterval(6)          // the asking Mac waits 10 s at most
        var made = [Data?](repeating: nil, count: items.count)
        var next = 0, bytes = 0
        let lock = NSLock()
        LabThumbs.slotLock.lock(); let sem = LabThumbs.slots; LabThumbs.slotLock.unlock()
        DispatchQueue.concurrentPerform(iterations: max(1, min(workers, items.count))) { _ in
            while true {
                lock.lock()
                let i = next
                next += 1
                let full = bytes > LabThumbs.maxAnswerBytes
                lock.unlock()
                if i >= items.count || full || Date() > deadline { return }
                guard let it = here(items[i]), items[i].count >= 4, let p = items[i][3] as? Int, LabThumbs.buckets.contains(p) else { continue }
                sem.wait()
                let d = make(it.path, p, it.size, it.modified)
                sem.signal()
                if let d = d {
                    lock.lock(); made[i] = d; bytes += d.count; lock.unlock()
                }
            }
        }
        var out: [[Any]] = []
        var total = 0
        for (i, d) in made.enumerated() {
            guard let d = d else { continue }
            if total + d.count > LabThumbs.maxAnswerBytes { break }
            total += d.count
            out.append([i, d.base64EncodedString()])
        }
        return ["thumbs": out]
    }
}
