// LabClip.swift  (PhotoLab P25 + lab network: picture descriptions shared between Macs)
// Before a search describes pictures itself, it asks the other PhotoLabs: first the Macs that may
// already hold descriptions (one database query on their side, nothing read), then the host Mac
// (server mode), which describes pictures of its own shares from its own disk - capped and at low
// priority, like thumbnails. Whatever is left is described here as before.
// 400 pictures per request (2 KB each). Same-file check on every answer (size, date within SMB's
// rounding). Never a share read on another Mac's behalf.

import Foundation

enum LabClip {
    static let chunk = 400

    /// Asks the other Macs for the vectors of `missing` (one folder per call); stores what comes back
    /// and returns it (path -> vector). Runs on the calling (search) thread; `stop` ends it.
    static func fetch(_ missing: [FileEntry], stop: () -> Bool) -> [String: [Float]] {
        let lab = LabNetwork.shared
        guard lab.isOn, let first = missing.first else { return [:] }
        let folder = Paths.parent(first.path)
        guard let sp = LabSharePath.from(folder, volumes: VolumeRegistry.shared.volumes) else { return [:] }
        let hosts = Set(lab.serverPeers().map { "\($0.host):\($0.port)" })
        // Caches first (cheap for them), hosts last (they may describe pictures).
        let peers = lab.okPeersSnapshot().sorted { !hosts.contains("\($0.host):\($0.port)") && hosts.contains("\($1.host):\($1.port)") }
        guard !peers.isEmpty else { return [:] }
        let me = lab.identity
        var left = missing.filter { Paths.parent($0.path) == folder }
        var got: [String: [Float]] = [:]
        for p in peers {
            if left.isEmpty || stop() { break }
            let isHost = hosts.contains("\(p.host):\(p.port)")
            var at = 0
            var still: [FileEntry] = []
            while at < left.count && !stop() {
                let part = Array(left[at..<min(at + chunk, left.count)])
                at += chunk
                let items = part.map { e -> [Any] in [e.name, Double(e.size), e.modified] }
                guard case .ok(let r, _, _) = LabClient.call(host: p.host, port: p.port, me: me, method: "clip.get",
                                                             params: ["folder": sp.dict, "items": items, "describe": isHost],
                                                             timeout: isHost ? 12 : 5) else {
                    still += part + Array(left[min(at, left.count)...])
                    at = left.count
                    break
                }
                var answered = Set<Int>()
                for pair in r["vectors"] as? [[Any]] ?? [] {
                    guard pair.count == 2, let i = pair[0] as? Int, i >= 0, i < part.count, let b = pair[1] as? String,
                        let d = Data(base64Encoded: b), let v = ClipStore.vector(d) else { continue }
                    let e = part[i]
                    SemanticSearch.shared.store?.put(e.path, size: e.size, modified: e.modified, vector: v)
                    got[e.path] = v
                    answered.insert(i)
                }
                still += part.enumerated().filter { !answered.contains($0.offset) }.map { $0.element }
            }
            left = still
        }
        if !got.isEmpty { App.log.info("LAB clip: \(got.count) picture description(s) from other Macs") }
        return got
    }

    // MARK: Answering (worker thread)

    private static let describing = DispatchSemaphore(value: 1)

    static func answer(_ params: [String: Any], served: [ServedShare], workers: Int) -> [String: Any] {
        guard let fd = params["folder"] as? [String: Any], let sp = LabSharePath(fd), let store = SemanticSearch.shared.store else {
            return ["vectors": []]
        }
        let servedHere = ServedShares.local(sp, in: served)
        guard let folder = servedHere ?? sp.local(volumes: VolumeRegistry.shared.volumes) else { return ["vectors": []] }
        let items = Array((params["items"] as? [[Any]] ?? []).prefix(chunk))
        let known = store.all(folder: folder)
        var out: [[Any]] = []
        var todo: [(Int, FileEntry)] = []
        for (i, a) in items.enumerated() {
            guard a.count >= 3, let n = a[0] as? String, !n.isEmpty, !n.contains("/"), n != "..",
                let s = (a[1] as? NSNumber)?.int64Value, let m = (a[2] as? NSNumber)?.doubleValue else { continue }
            let path = folder + "/" + n
            if let k = known[path], ServedShares.sameFile(size: s, modified: m, size: k.0, modified: k.1) {
                out.append([i, ClipStore.blob(k.2).base64EncodedString()])
                continue
            }
            // Only the host describes, and only pictures on its own disk that are the same file.
            guard servedHere != nil, (params["describe"] as? Bool) == true else { continue }
            var err: Int32 = 0
            if let e = FileEntry.make(path: path, err: &err), e.kind == .file, ServedShares.sameFile(size: s, modified: m, size: e.size, modified: e.modified) {
                todo.append((i, e))
            }
        }
        if !todo.isEmpty, let visual = ClipEngine.modelPath(faceModels: Faces.shared.modelsDir),
            describing.wait(timeout: .now() + 2) == .success {
            defer { describing.signal() }
            let deadline = Date().addingTimeInterval(9)       // the asking Mac waits 12 s
            var next = 0
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: max(1, min(workers, 3, todo.count))) { _ in
                while true {
                    lock.lock(); let k = next; next += 1; lock.unlock()
                    if k >= todo.count || Date() > deadline { return }
                    if let v = SemanticSearch.shared.vector(for: todo[k].1, visual: visual) {
                        lock.lock(); out.append([todo[k].0, ClipStore.blob(v).base64EncodedString()]); lock.unlock()
                    }
                }
            }
        }
        return ["vectors": out]
    }
}
