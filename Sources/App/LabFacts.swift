// LabFacts.swift  (PhotoLab P21: picture details from the Mac hosting the share)
// A contact sheet on a share served by a host Mac (server mode) gets its pictures' details (stars,
// label, colour class, camera, lens, size, exposure, dates) from that Mac, read from its own disk
// and remembered there for every Mac - instead of reading each picture and its sidecar over the
// network. 200 pictures per request, fetched ahead of the reading loop; a picture the host does not
// answer for in time (3 s) is read here as always.

import Foundation

final class RemoteFacts {
    private static let chunk = 200

    private let cond = NSCondition()
    /// sidecar nil: read by the host from its own disk; a number: held by another Mac, read with that sidecar date.
    private var got: [String: (facts: PhotoFacts, sidecar: Double?)] = [:]
    private var chunkOf: [String: Int] = [:]
    private var current = 0               // chunk being fetched; earlier ones are done
    private var stopped = false

    /// Starts fetching (background) when other Macs may hold or serve the folder of `photos`; nil otherwise.
    /// Any thread (uses the lab's thread-safe snapshots).
    static func start(_ photos: [FileEntry]) -> RemoteFacts? {
        let lab = LabNetwork.shared
        guard lab.isOn, photos.count >= 2, let first = photos.first else { return nil }
        let hosts = lab.serverPeers()
        let peers = lab.okPeersSnapshot()
        guard !hosts.isEmpty || !peers.isEmpty else { return nil }
        let folder = Paths.parent(first.path)
        guard let sp = LabSharePath.from(folder, volumes: VolumeRegistry.shared.volumes) else { return nil }
        let mine = photos.filter { Paths.parent($0.path) == folder }
        guard !mine.isEmpty else { return nil }
        let r = RemoteFacts()
        for (i, e) in mine.enumerated() { r.chunkOf[e.path] = i / chunk }
        let me = lab.identity
        DispatchQueue.global(qos: .userInitiated).async { r.fetch(mine, sp: sp, hosts: hosts, peers: peers, me: me) }
        return r
    }

    private func fetch(_ photos: [FileEntry], sp: LabSharePath, hosts: [(host: String, port: Int)],
                       peers: [(host: String, port: Int)], me: LabIdentity) {
        var candidates = hosts
        var holders = peers                 // alpha.79: Macs that may hold this folder's details in memory
        var k = 0
        var fromHost = 0, fromMemory = 0, total = 0
        while k * RemoteFacts.chunk < photos.count {
            cond.lock(); let stop = stopped; current = k; cond.unlock()
            if stop || (candidates.isEmpty && holders.isEmpty) { break }
            let part = Array(photos[(k * RemoteFacts.chunk)..<min((k + 1) * RemoteFacts.chunk, photos.count)])
            // 1. alpha.79: every Mac at once, from memory only (no reads on their side; short).
            var held: [String: (facts: PhotoFacts, sidecar: Double?)] = [:]
            if !holders.isEmpty {
                let items = part.map { e -> [Any] in [e.name, Double(e.size), e.modified] }
                var answers = [[Int: (PhotoFacts, Double)]](repeating: [:], count: holders.count)
                let lock = NSLock()
                let asked = holders
                DispatchQueue.concurrentPerform(iterations: asked.count) { i in
                    guard case .ok(let r, _, _) = LabClient.call(host: asked[i].host, port: asked[i].port, me: me, method: "facts.get",
                                                                 params: ["folder": sp.dict, "items": items, "memory": true], timeout: 2) else { return }
                    var m: [Int: (PhotoFacts, Double)] = [:]
                    for t in r["facts"] as? [[Any]] ?? [] {
                        guard t.count == 3, let j = t[0] as? Int, j >= 0, j < part.count, let d = t[1] as? [String: Any],
                            let f = PhotoFacts(labDict: d), let sc = (t[2] as? NSNumber)?.doubleValue else { continue }
                        m[j] = (f, sc)
                    }
                    lock.lock(); answers[i] = m; lock.unlock()
                }
                for m in answers { for (j, v) in m where held[part[j].path] == nil { held[part[j].path] = (v.0, v.1) } }
                // A Mac holding none of this part is not asked for the next parts.
                holders = holders.indices.filter { !answers[$0].isEmpty }.map { holders[$0] }
                fromMemory += held.count
                if !held.isEmpty {
                    cond.lock(); for (p, v) in held { got[p] = v }; cond.broadcast(); cond.unlock()
                }
            }
            // 2. The host, for the rest: read from its own disk.
            let rest = part.filter { held[$0.path] == nil }
            let items = rest.map { e -> [Any] in [e.name, Double(e.size), e.modified] }
            var answered: [String: PhotoFacts]? = rest.isEmpty ? [:] : nil
            while answered == nil, let h = candidates.first {
                if case .ok(let r, _, _) = LabClient.call(host: h.host, port: h.port, me: me, method: "facts.get",
                                                           params: ["folder": sp.dict, "items": items], timeout: 10) {
                    var m: [String: PhotoFacts] = [:]
                    for pair in r["facts"] as? [[Any]] ?? [] {
                        guard pair.count >= 2, let i = pair[0] as? Int, i >= 0, i < rest.count,
                            let d = pair[1] as? [String: Any], let f = PhotoFacts(labDict: d) else { continue }
                        m[rest[i].path] = f
                    }
                    // A Mac not serving this folder answers nothing: try the next one.
                    if m.isEmpty && (r["serving"] as? Bool) != true { candidates.removeFirst(); continue }
                    answered = m
                } else {
                    candidates.removeFirst()
                }
            }
            if let a = answered, !a.isEmpty {
                cond.lock()
                for (p, f) in a { got[p] = (f, nil) }
                cond.unlock()
                fromHost += a.count
            }
            total += part.count
            k += 1
        }
        cond.lock()
        current = Int.max
        cond.broadcast()
        cond.unlock()
        if fromHost + fromMemory > 0 {
            App.log.info("LAB facts: \(fromMemory) of \(total) picture details from other Macs' memory, \(fromHost) from the host Mac (not read over the share)")
        }
    }

    /// Another Mac's details for `path` (waits up to 3 s while its batch is on the way), or nil: read here.
    func facts(for path: String) -> (facts: PhotoFacts, sidecar: Double?)? {
        cond.lock()
        defer { cond.unlock() }
        guard let c = chunkOf[path] else { return nil }
        let limit = Date().addingTimeInterval(3)
        while true {
            if let f = got[path] { return f }
            // Its batch is done without it, or not asked yet (the reading loop is ahead): read here.
            if stopped || c != current { return nil }
            if !cond.wait(until: limit) { return nil }
        }
    }

    func cancel() {
        cond.lock(); stopped = true; cond.broadcast(); cond.unlock()
    }

    // MARK: The host's side

    private static let oneAtATime = DispatchSemaphore(value: 1)

    /// "facts.get" for a folder this Mac serves (worker thread). Same-file check as for thumbnails.
    static func answer(_ params: [String: Any], served: [ServedShare]) -> [String: Any] {
        if params["memory"] as? Bool == true { return answerFromMemory(params, served: served) }
        guard let fd = params["folder"] as? [String: Any], let sp = LabSharePath(fd),
            let folder = ServedShares.local(sp, in: served) else { return ["facts": [], "serving": false] }
        var entries: [FileEntry] = []
        var index: [String: Int] = [:]
        for (i, a) in (params["items"] as? [[Any]] ?? []).prefix(chunk).enumerated() {
            guard a.count >= 3, let n = a[0] as? String, !n.isEmpty, !n.contains("/"), n != "..",
                let s = (a[1] as? NSNumber)?.int64Value, let m = (a[2] as? NSNumber)?.doubleValue else { continue }
            var err: Int32 = 0
            guard let e = FileEntry.make(path: folder + "/" + n, err: &err), e.kind == .file,
                ServedShares.sameFile(size: s, modified: m, size: e.size, modified: e.modified) else { continue }
            entries.append(e)
            index[e.path] = i
        }
        if entries.isEmpty { return ["facts": [], "serving": true] }
        // One folder's details at a time for others: the person at this Mac comes first.
        guard oneAtATime.wait(timeout: .now() + 8) == .success else { return ["facts": [], "serving": true] }
        defer { oneAtATime.signal() }
        let read = PhotoFactsStore.shared.readHere(entries, timeout: 8)
        var out: [[Any]] = []
        for (p, f) in read { if let i = index[p] { out.append([i, f.labDict]) } }
        return ["facts": out, "serving": true]
    }

    /// alpha.79: "facts.get" with memory=true - details this Mac already holds (PhotoFactsStore's memory), with
    /// the sidecar date each was read with. Nothing is read: not the share, not this Mac's own disk.
    static func answerFromMemory(_ params: [String: Any], served: [ServedShare]) -> [String: Any] {
        guard let fd = params["folder"] as? [String: Any], let sp = LabSharePath(fd),
            let folder = ServedShares.local(sp, in: served) ?? sp.local(volumes: VolumeRegistry.shared.volumes) else { return ["facts": []] }
        var out: [[Any]] = []
        for (i, a) in (params["items"] as? [[Any]] ?? []).prefix(chunk).enumerated() {
            guard a.count >= 3, let n = a[0] as? String, !n.isEmpty, !n.contains("/"), n != "..",
                let sz = (a[1] as? NSNumber)?.int64Value, let m = (a[2] as? NSNumber)?.doubleValue,
                let h = PhotoFactsStore.shared.remembered(folder + "/" + n, size: sz, modified: m) else { continue }
            out.append([i, h.facts.labDict, h.sidecar])
        }
        return ["facts": out]
    }
}
