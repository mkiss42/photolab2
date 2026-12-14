// IBLive.swift - InstaBinder: Live Binder (alpha.133, user: "add BinderDrop's Live Binder feature to InstaBinder").
// A source folder is watched; a new picture becomes a page as soon as it is complete (BinderDrop's file stability
// check: the same size, date and file for a few seconds, and a JPEG / PNG / TIFF that ends as it should) and its PDF
// is exported into the destination folder at once. A page whose PDF was exported and then edited waits for Apply:
// its new PDF is exported with the next revision ending (_R, _RA, _RB ...) and the PDF it replaces is moved into
// "z_Previous Versions" in the destination folder (through PhotoLab). Foundation only: the self-test runs it.

import Foundation

/// What Live Binder watches and where its PDFs go (kept in the binder's working file).
struct IBLiveConfig: Equatable {
    var source = ""
    var dest = ""
    var settle: Double = 5
    var subfolders = false

    var json: [String: Any] { return ["source": source, "dest": dest, "settle": settle, "subfolders": subfolders] }
    init() {}
    init?(json j: [String: Any]?) {
        guard let j = j, let s = j["source"] as? String, let d = j["dest"] as? String, !s.isEmpty, !d.isEmpty else { return nil }
        source = s
        dest = d
        settle = max(2, min(300, (j["settle"] as? NSNumber)?.doubleValue ?? 5))
        subfolders = (j["subfolders"] as? Bool) ?? false
    }
}

/// A page's exported PDF: the name it was given (without a revision), its revision, the PDF now current and what
/// the page looked like then (its fingerprint).
struct IBLiveRecord: Equatable {
    var base = ""
    var rev = 0
    var pdf = ""
    var fingerprint = ""
    var source = ""                // the watched picture it came from ("" for a page added by hand)
    var images: [String] = []      // alpha.136: the pictures its PDF shows ([] in records made by alpha.133-135)
    var idml = ""                  // alpha.166: its one-page IDML (hidden folder), for the combined IDML

    var json: [String: Any] { return ["base": base, "rev": rev, "pdf": pdf, "fp": fingerprint, "source": source, "images": images, "idml": idml] }
    init(base: String, rev: Int, pdf: String, fingerprint: String, source: String, images: [String] = []) {
        self.base = base; self.rev = rev; self.pdf = pdf; self.fingerprint = fingerprint; self.source = source; self.images = images
    }
    init?(json j: Any?) {
        guard let j = j as? [String: Any], let b = j["base"] as? String else { return nil }
        base = b
        rev = (j["rev"] as? NSNumber)?.intValue ?? 0
        pdf = j["pdf"] as? String ?? ""
        fingerprint = j["fp"] as? String ?? ""
        source = j["source"] as? String ?? ""
        images = j["images"] as? [String] ?? []
        idml = j["idml"] as? String ?? ""
    }
}

/// alpha.142 (user, Resume): the pictures in the source now that Live Binder never saw and that aren't in the binder,
/// oldest first (the order they arrived in). `found`: scan() of the source (picture -> [size, mtime ms, inode]).
enum IBLiveResume {
    static func arrived(found: [String: [Double]], known: Set<String>, inBinder: Set<String>) -> [String] {
        return found.filter { !known.contains($0.key) && !inBinder.contains($0.key) }
            .sorted { ($0.value.count > 1 ? $0.value[1] : 0, $0.key) < ($1.value.count > 1 ? $1.value[1] : 0, $1.key) }
            .map { $0.key }
    }
}

/// What Apply does (alpha.136): the pages to export (`fresh`: under a new name, revision 0 - the page now shows other
/// pictures than its PDF) and the records whose PDF only goes into z_Previous Versions (their page is gone: its
/// picture was put on another page, or the page was deleted or left out).
struct IBLivePlan: Equatable {
    var exports: [String] = []
    var fresh: Set<String> = []
    var retire: [String] = []
    var count: Int { return exports.count + retire.count }
}

enum IBLive {
    static let previous = "z_Previous Versions"
    /// alpha.166 (user): the pages' one-page IDMLs (for the combined IDML), hidden in the destination folder.
    static let idmlFolder = "z_InstaBinder IDML"

    /// alpha.166: what the live combined files are made of - each exported page's PDF and IDML, in the binder's
    /// order; nil while a page has no PDF yet (it is being exported). Pages without an IDML (made before alpha.166)
    /// leave the IDML out (`idml` nil) but not the PDF.
    static func combinedSources(pages: [IBPage], records: [String: IBLiveRecord]) -> (pdfs: [String], idmls: [String]?)? {
        var pdfs: [String] = [], idmls: [String] = []
        var allIDML = true
        for p in pages where !p.isMarker {
            guard let r = records[p.id], !r.pdf.isEmpty else { return nil }
            pdfs.append(r.pdf)
            if r.idml.isEmpty { allIDML = false } else { idmls.append(r.idml) }
        }
        if pdfs.isEmpty { return nil }
        return (pdfs, allIDML ? idmls : nil)
    }
    /// alpha.142 (user): the combined files are rebuilt this long after the last new picture (and at once on Apply).
    static let combinedQuiet: TimeInterval = 20

    /// The pictures a record's PDF shows: its own list, or (records made before alpha.136) the page's pictures when the
    /// PDF's name still ends with the page's shot names.
    static func shownImages(_ r: IBLiveRecord, page: IBPage?, shots: (IBPage) -> String) -> [String] {
        if !r.images.isEmpty { return r.images }
        guard let p = page else { return [] }
        return r.base.hasSuffix("_" + shots(p)) || r.base == shots(p) ? p.images : []
    }

    /// Apply's work. `pages`: the binder's pages (not Outs); `fingerprints`: each page's fingerprint now.
    /// - a page with a PDF whose pictures are the same: exported again (next revision) when it changed or is forced;
    /// - a page with a PDF that now shows other pictures (pictures combined onto it): a fresh PDF, the old one retired;
    /// - a page without a PDF holding a picture whose PDF is retired (a 4-up's spilled picture): a fresh PDF;
    /// - a PDF whose page is gone: retired (once this Apply's exports are made).
    static func plan(pages: [IBPage], fingerprints: [String: String], records: [String: IBLiveRecord], forced: Set<String>,
                     inFlight: Set<String>, shots: (IBPage) -> String) -> IBLivePlan {
        var out = IBLivePlan()
        let byID = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var freed = Set<String>()
        for (id, r) in records.sorted(by: { $0.key < $1.key }) where !inFlight.contains(id) {
            if let p = byID[id] {
                let shown = shownImages(r, page: p, shots: shots)
                if Set(shown) != Set(p.images) {
                    out.fresh.insert(id)
                    freed.formUnion(shown)
                }
            } else {
                if !r.pdf.isEmpty { out.retire.append(id) }
                freed.formUnion(shownImages(r, page: nil, shots: shots))
            }
        }
        for p in pages where !p.isMarker && !inFlight.contains(p.id) {
            if let r = records[p.id] {
                if out.fresh.contains(p.id) || forced.contains(p.id) || fingerprints[p.id] != r.fingerprint { out.exports.append(p.id) }
            } else if !freed.isDisjoint(with: p.images) {
                out.exports.append(p.id)
                out.fresh.insert(p.id)
            }
        }
        return out
    }

    /// The name of revision `rev` of a page's PDF: base, base_R, base_RA ...
    static func name(_ base: String, rev: Int) -> String { return base + IBNames.revSuffix(rev) }

    /// What a page's PDF depends on: the page, the binder's settings, the turns and highlights of its pictures and its
    /// captions as they come out (so {page} counts only where it is used). Equal fingerprints = nothing to export.
    static func fingerprint(_ page: IBPage, settings: IBSettings, turns: [String: Int], highlights: [String: IBHighlight],
                            number: Int, total: Int) -> String {
        var j: [String: Any] = ["page": page.json, "settings": settings.json]
        var t: [String: Any] = [:], h: [String: Any] = [:]
        for img in page.images {
            if let v = turns[img], v % 4 != 0 { t[img] = v }
            if let v = highlights[img] { h[img] = v.json }
        }
        j["turns"] = t
        j["highlights"] = h
        j["captions"] = [IBCaptions.own(IBCaptions.globalTemplate(page, settings), page: page, number: number, total: total),
                         IBCaptions.own(page.custom, page: page, number: number, total: total)]
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys]) else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    // MARK: the file stability check (BinderDrop's)

    /// A file's signature: size, modification time (ms), file number.
    static func signature(_ path: String) -> [Double]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), (a[.type] as? FileAttributeType) == .typeRegular else { return nil }
        let size = (a[.size] as? NSNumber)?.doubleValue ?? 0
        let mt = ((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let ino = (a[.systemFileNumber] as? NSNumber)?.doubleValue ?? 0
        return [size, (mt * 1000).rounded() / 1000, ino]
    }

    /// Ready to use: seen with the same signature for `settle` seconds, its date at least `settle` seconds old, not empty.
    static func settled(firstSeen: Double, sig: [Double], now: Double, settle: Double) -> Bool {
        guard sig.count == 3, sig[0] > 0 else { return false }
        return now - firstSeen >= settle && now - sig[1] >= settle
    }

    /// The end of the file is there (a copy still running has not written it yet): JPEG FFD9, PNG IEND, TIFF's
    /// directory inside the file. Other types: true.
    static func looksComplete(_ path: String) -> Bool {
        guard let f = FileHandle(forReadingAtPath: path) else { return false }
        defer { f.closeFile() }
        let size = Int64(f.seekToEndOfFile())
        f.seek(toFileOffset: 0)
        let head = [UInt8](f.readData(ofLength: 16))
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "jpg" || ext == "jpeg" {
            if head.count < 2 || head[0] != 0xFF || head[1] != 0xD8 { return false }
            f.seek(toFileOffset: UInt64(max(0, size - 4096)))
            let whole = [UInt8](f.readDataToEndOfFile())
            var tail = whole
            while let l = tail.last, [0, 13, 10, 9, 32].contains(l) { tail.removeLast() }
            if tail.count >= 2 && tail[tail.count - 2] == 0xFF && tail[tail.count - 1] == 0xD9 { return true }
            let last = Array(whole.suffix(2048))
            if last.count >= 2 { for i in 0..<(last.count - 1) where last[i] == 0xFF && last[i + 1] == 0xD9 { return true } }
            return false
        }
        if ext == "png" {
            f.seek(toFileOffset: UInt64(max(0, size - 64)))
            return String(decoding: f.readDataToEndOfFile(), as: UTF8.self).contains("IEND")
        }
        if ext == "tif" || ext == "tiff" {
            guard head.count >= 8 else { return false }
            let le = head[0] == 0x49
            let off = le ? (UInt64(head[4]) | UInt64(head[5]) << 8 | UInt64(head[6]) << 16 | UInt64(head[7]) << 24)
                : (UInt64(head[4]) << 24 | UInt64(head[5]) << 16 | UInt64(head[6]) << 8 | UInt64(head[7]))
            return off > 0 && Int64(off) + 2 <= size
        }
        return true
    }

    /// The pictures in the source folder (not hidden, not "z_" folders, not the destination folder).
    static func scan(_ c: IBLiveConfig) -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        let dest = (c.dest as NSString).standardizingPath
        var stack = [c.source]
        while let dir = stack.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for n in names where !n.hasPrefix(".") {
                let p = (dir as NSString).appendingPathComponent(n)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if c.subfolders && !n.lowercased().hasPrefix("z_") && (p as NSString).standardizingPath != dest && !n.contains(".") { stack.append(p) }
                    continue
                }
                guard IBNames.isPicture(n), let s = signature(p) else { continue }
                out[p] = s
            }
        }
        return out
    }
}

/// Watches the source folder of one binder: new pictures (and pictures already exported that change) are handed
/// over once they are complete. Pause keeps watching but hands nothing over; Stop ends it.
final class IBLiveWatcher {
    enum State { case stopped, watching, paused }
    let config: IBLiveConfig
    private let lock = NSLock()
    private var _state = State.stopped
    private var baseline: [String: [Double]] = [:]
    private var handled: [String: [Double]] = [:]       // picture -> the signature it was handed over with
    private var _waiting = 0
    private var generation = 0
    /// On the main thread: (picture, changed: an earlier handed-over picture that changed).
    var onStable: ((String, Bool) -> Void)?
    var onNote: ((String) -> Void)?

    init(config: IBLiveConfig) { self.config = config }

    var state: State { lock.lock(); defer { lock.unlock() }; return _state }
    /// Pictures seen but not complete yet.
    var waiting: Int { lock.lock(); defer { lock.unlock() }; return _waiting }

    /// Starts (taking the pictures already there as the starting point: only new ones become pages) or resumes.
    func start(known: Set<String>) {
        lock.lock()
        if _state == .paused { _state = .watching; lock.unlock(); return }
        if _state == .watching { lock.unlock(); return }
        _state = .watching
        generation += 1
        let gen = generation
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let s = self else { return }
            let first = IBLive.scan(s.config)
            s.lock.lock()
            s.baseline = first
            for p in known { if let sig = first[p] { s.handled[p] = sig } }
            s.lock.unlock()
            s.loop(gen)
        }
    }

    /// alpha.142: every picture it has seen in the source (there at Start, or handed over) - kept in the binder so
    /// Resume can tell the ones that arrived while it was closed.
    var known: Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(baseline.keys).union(handled.keys)
    }

    func pause() { lock.lock(); if _state == .watching { _state = .paused }; lock.unlock() }
    func stop() { lock.lock(); _state = .stopped; generation += 1; lock.unlock() }

    private func loop(_ gen: Int) {
        var seen: [String: ([Double], Double)] = [:]
        var noted = Set<String>()
        while true {
            Thread.sleep(forTimeInterval: 2)
            lock.lock()
            let alive = generation == gen && _state != .stopped
            let paused = _state == .paused
            lock.unlock()
            if !alive { return }
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: config.source, isDirectory: &isDir) || !isDir.boolValue {
                DispatchQueue.main.async { [weak self] in self?.onNote?("The source folder isn't available (is the drive connected?)") }
                continue
            }
            let now = Date().timeIntervalSince1970
            let cur = IBLive.scan(config)
            for p in Array(seen.keys) where cur[p] == nil { seen.removeValue(forKey: p) }
            var pending = 0
            for (p, sig) in cur.sorted(by: { ($0.value[1], $0.key) < ($1.value[1], $1.key) }) {
                lock.lock()
                let base = baseline[p], done = handled[p]
                lock.unlock()
                if let b = base, b == sig { continue }                       // there when Live Binder started
                if let d = done, d == sig { continue }                       // handed over already
                guard let o = seen[p], o.0 == sig else { seen[p] = (sig, now); pending += 1; continue }
                if !IBLive.settled(firstSeen: o.1, sig: sig, now: now, settle: config.settle) { pending += 1; continue }
                if !IBLive.looksComplete(p) && now - o.1 < 60 {
                    pending += 1
                    if noted.insert(p).inserted {
                        DispatchQueue.main.async { [weak self] in self?.onNote?("Waiting for \((p as NSString).lastPathComponent) to finish copying") }
                    }
                    continue
                }
                if paused { pending += 1; continue }
                noted.remove(p)
                lock.lock()
                let changed = done != nil || base != nil
                handled[p] = sig
                lock.unlock()
                DispatchQueue.main.async { [weak self] in self?.onStable?(p, changed) }
            }
            lock.lock(); _waiting = pending; lock.unlock()
        }
    }
}
