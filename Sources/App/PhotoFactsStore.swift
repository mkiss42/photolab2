// PhotoFactsStore.swift
// Reads rating, label, camera and lens for the pictures in the current folder (photography mode),
// in the background: macOS first, ExifTool in batches for files macOS can't read, then the XMP
// sidecar's rating and label on top. Results are remembered per file (size + modified date + sidecar
// date), so a folder is read once. Read-only.

import Foundation

final class PhotoFactsStore {
    static let shared = PhotoFactsStore()

    private struct Stamp: Equatable {
        let size: Int64
        let modified: Double
        let sidecar: Double
        static func == (a: Stamp, b: Stamp) -> Bool { return a.size == b.size && a.modified == b.modified && a.sidecar == b.sidecar }
    }
    private var memo: [String: (Stamp, PhotoFacts)] = [:]

    /// alpha.66 (P21): details from the Mac hosting the share, when it serves this folder. Called on the
    /// loading thread with the pictures to load; nil = read them here as always.
    static var remote: (([FileEntry]) -> RemoteFacts?)?
    private let lock = NSLock()
    private var running = AtomicInt()

    /// Load facts for `entries`. `onBatch` gets newly known facts (main thread), `onDone` when finished.
    /// Starting a new load cancels the previous one.
    /// separate: a small read of its own (the pictures just written) that neither stops nor is stopped by
    /// the folder's read.
    func load(_ entries: [FileEntry], separate: Bool = false, qos: DispatchQoS.QoSClass = .userInitiated, useRemote: Bool = true,
              onBatch: @escaping ([String: PhotoFacts], Int, Int) -> Void, onDone: @escaping () -> Void) {
        let flag = separate ? AtomicInt() : running
        if !separate { running.value += 1 }
        let token = flag.value
        let photos = entries.filter { $0.kind == .file && PhotoFormats.isImage($0.name) }
        DispatchQueue.global(qos: qos).async { [weak self] in
            guard let s = self else { return }
            let total = photos.count
            let remote = useRemote ? PhotoFactsStore.remote?(photos) : nil
            defer { remote?.cancel() }
            var done = 0
            var batch: [String: PhotoFacts] = [:]
            var forExifTool: [(FileEntry, Stamp, PhotoFacts)] = []
            let started = Date()
            func flush(force: Bool) {
                if batch.isEmpty && !force { return }
                let b = batch, d = done
                batch = [:]
                DispatchQueue.main.async { if flag.value == token { onBatch(b, d, total) } }
            }
            // PhotoLab: what is on screen first (the grid tells us as you scroll), then the rest in order.
            var byPath: [String: FileEntry] = [:]
            for e in photos { byPath[e.path] = e }
            var taken = Set<String>()
            var cursor = 0
            func next() -> FileEntry? {
                for p in s.onScreen() where !taken.contains(p) {
                    if let e = byPath[p] { taken.insert(p); return e }
                }
                while cursor < photos.count {
                    let e = photos[cursor]
                    cursor += 1
                    if taken.insert(e.path).inserted { return e }
                }
                return nil
            }
            var waited = false
            while let e = next() {
                if flag.value != token { return }
                // alpha.32: a move or copy of ours is working in this folder: wait until it is done
                // (reading here meanwhile slowed the move down many times on a share).
                while BusyFolders.isBusy(Paths.parent(e.path), holding: !waited) {
                    waited = true
                    if flag.value != token { return }
                    usleep(200_000)
                }
                // The host Mac read it from its own disk: nothing read over the share for this one.
                // alpha.79: or another Mac held it in memory - used when the sidecar here is the one it was
                // read with (a lookup, no reading), else read here as always.
                if let r = remote, let got = r.facts(for: e.path) {
                    if let theirs = got.sidecar {
                        var here = -1.0
                        if let sc = Sidecars.find(for: e.path) {
                            var err: Int32 = 0
                            here = Sys.lstatInfo(sc, &err)?.modified ?? -1
                        }
                        if LabFactsStamp.sidecarMatches(here, theirs) {
                            s.remember(e.path, Stamp(size: e.size, modified: e.modified, sidecar: here), got.facts)
                            batch[e.path] = got.facts
                            done += 1
                            if batch.count >= 4 { flush(force: false) }
                            continue
                        }
                    } else {
                        s.remember(e.path, Stamp(size: e.size, modified: e.modified, sidecar: -2), got.facts)
                        batch[e.path] = got.facts
                        done += 1
                        if batch.count >= 4 { flush(force: false) }
                        continue
                    }
                }
                let sc = Sidecars.find(for: e.path)
                var scStamp = -1.0
                if let sc = sc {
                    var err: Int32 = 0
                    scStamp = Sys.lstatInfo(sc, &err)?.modified ?? -1
                }
                let stamp = Stamp(size: e.size, modified: e.modified, sidecar: scStamp)
                s.lock.lock()
                let known = s.memo[e.path]
                s.lock.unlock()
                if let k = known, k.0 == stamp {
                    batch[e.path] = k.1
                    done += 1
                } else {
                    var (f, readable) = PhotoFactsReader.readNative(path: e.path)
                    // 0.18: the newer set wins whole - the sidecar's if it was changed after the picture.
                    // PhotoLab S6: metadata dates first when both sides have one (the sidecar is small: read once).
                    if let sc = sc, let x = XMPReader.read(path: sc),
                        MetaPlan.current(imageModified: e.modified, sidecarModified: scStamp,
                                         imageMetadataDate: f.metadataDate, sidecarMetadataDate: x.metadataDate) == .sidecar {
                        f.use(sidecar: x)
                    }
                    if readable || ExifTool.command == nil {
                        s.remember(e.path, stamp, f)
                        batch[e.path] = f
                        done += 1
                    } else {
                        forExifTool.append((e, stamp, f))
                    }
                }
                if batch.count >= 4 { flush(force: false) }   // PhotoLab: small chunks - the sheet fills in as it goes
            }
            flush(force: false)
            // Files macOS couldn't read: ExifTool, 50 at a time.
            var i = 0
            while i < forExifTool.count {
                if flag.value != token { return }
                let chunk = Array(forExifTool[i..<min(i + 8, forExifTool.count)])
                let got = PhotoFactsReader.readBatchExifTool(chunk.map { $0.0.path })
                for (e, stamp, native) in chunk {
                    var f = got[e.path] ?? native
                    if stamp.sidecar >= 0, MetaPlan.current(imageModified: e.modified, sidecarModified: stamp.sidecar) == .sidecar,
                        let sc = Sidecars.find(for: e.path), let x = XMPReader.read(path: sc) { f.use(sidecar: x) }
                    if got[e.path] != nil { s.remember(e.path, stamp, f) }
                    batch[e.path] = f
                    done += 1
                }
                flush(force: true)
                i += 8
            }
            flush(force: true)
            Log.shared?.info(String(format: "Photo details read for %d pictures (%d via ExifTool) in %.1f s",
                                    total, forExifTool.count, Date().timeIntervalSince(started)))
            DispatchQueue.main.async { if flag.value == token { onDone() } }
        }
    }

    func cancel() { running.value += 1 }

    /// The host Mac's side: details of pictures on its own disk, read (or remembered) here, waiting at
    /// most `timeout`. Low priority; never asks another Mac.
    func readHere(_ entries: [FileEntry], timeout: Double) -> [String: PhotoFacts] {
        var out: [String: PhotoFacts] = [:]
        let lock = NSLock()
        let done = DispatchSemaphore(value: 0)
        load(entries, separate: true, qos: .utility, useRemote: false, onBatch: { b, _, _ in
            lock.lock(); for (k, v) in b { out[k] = v }; lock.unlock()
        }, onDone: { done.signal() })
        _ = done.wait(timeout: .now() + timeout)
        lock.lock(); defer { lock.unlock() }
        return out
    }

    /// alpha.32: moved pictures keep the details already read (a move changes neither size nor date).
    func moved(_ pairs: [(from: String, to: String)]) {
        lock.lock()
        for (a, b) in pairs { if let m = memo.removeValue(forKey: a) { memo[b] = m } }
        lock.unlock()
    }

    /// Clear All Disposable Caches: forget remembered ratings/labels (read again when needed).
    func clearMemory() {
        lock.lock()
        memo.removeAll()
        lock.unlock()
    }

    var memoryCount: Int {
        lock.lock(); defer { lock.unlock() }
        return memo.count
    }

    // PhotoLab: the pictures on screen now (top first), set by the thumbnail grid as it scrolls.
    private var screen: [String] = []
    func setOnScreen(_ paths: [String]) {
        lock.lock(); screen = paths; lock.unlock()
    }
    fileprivate func onScreen() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return screen
    }

    /// PhotoLab: written by PhotoLab - read again next time. (The listing in memory still has the old
    /// size and date, so the remembered values would otherwise come back: a DNG, which has no sidecar
    /// whose date would change, kept showing its old stars.)
    /// alpha.70 (user: after a rename the details under the thumbnails disappeared until a refresh): a
    /// renamed file keeps its details - a rename changes no size or date, its sidecar moves with it.
    func renamed(_ pairs: [(from: String, to: String)]) {
        lock.lock()
        for p in pairs { if let m = memo[p.from] { memo[p.to] = m } }
        lock.unlock()
    }

    func forget(_ paths: [String]) {
        lock.lock()
        for p in paths { memo.removeValue(forKey: p) }
        lock.unlock()
    }

    /// alpha.79 (lab): details remembered for this file at this size and date, with the sidecar date they
    /// were read with (-1: no sidecar). Never details that came from another Mac (their sidecar is unknown).
    /// Memory only: nothing is read.
    func remembered(_ path: String, size: Int64, modified: Double) -> (facts: PhotoFacts, sidecar: Double)? {
        lock.lock(); defer { lock.unlock() }
        guard let m = memo[path], m.0.sidecar > -1.5,
            ServedShares.sameFile(size: size, modified: modified, size: m.0.size, modified: m.0.modified) else { return nil }
        return (m.1, m.0.sidecar)
    }

    private func remember(_ path: String, _ stamp: Stamp, _ f: PhotoFacts) {
        lock.lock()
        memo[path] = (stamp, f)
        if memo.count > 50_000 { memo.removeAll() }
        lock.unlock()
    }
}
