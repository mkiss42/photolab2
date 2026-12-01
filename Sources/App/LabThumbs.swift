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

    private func fetch(folder: String, sp: LabSharePath, entries: [FileEntry], px: Int,
                       peers: [(host: String, port: Int)], me: LabIdentity, state: Folder) {
        guard let store = App.thumbs else { return }
        let want = Array(entries.filter {
            $0.kind == .file && $0.path.hasPrefix(folder + "/") && !$0.name.contains("/")
                && (PhotoFormats.isImage($0.name) || FastPreview.thumbnailable($0.name))
                && !store.has(path: $0.path + "|\(px)", size: $0.size, modified: $0.modified)
        }.prefix(5000))
        let items = want.map { e -> [Any] in [e.name, Double(e.size), e.modified] }
        if items.isEmpty { return }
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
        if taken.isEmpty { return }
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
                if stored.count < part.count { break }       // that Mac lost some meanwhile: the rest are made here
            }
        }
        App.log.info("LAB thumbs: \(got) of \(items.count) from other Macs (no share reads for those)")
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
    func answer(_ method: String, _ params: [String: Any], store: PreviewCache?, volumes: [VolumeRecord]) -> [String: Any]? {
        guard let store = store, let fd = params["folder"] as? [String: Any], let sp = LabSharePath(fd),
            let folder = sp.local(volumes: volumes) else { return method.hasPrefix("thumbs.") ? ["have": [], "thumbs": []] : nil }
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
}
