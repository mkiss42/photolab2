// Ingest.swift  (PhotoLab, after PhotoLab 1's ingest_service.py and Photo Mechanic's Ingest)
// Copy a memory card (or any folder) into the lab: shots (RAW + JPEG + sidecars with one name) travel
// together, get a destination folder and new names from variables, the metadata template is written to
// the copies, a second copy can go to a backup place, and shots already ingested are skipped.
//
//   Folder template  {seqn} = the RUN number (one per ingest: "shoot 006"), +1 for the next run.
//   Rename template  {seqn} = the SHOT number, +1 per shot (RAW and JPEG of one shot share it).
//   Both keep typed leading zeros: "007" -> 007, 008...
//   "/" in either template makes sub-folders; each part is cleaned (no ":", no leading dots).
//
// File safety (CLAUDE.md rule 3): nothing is changed on the card, ever - the "already ingested" list
// is kept in PhotoLab's own folder (AppFiles). Copies go through FileOperations.copyVerified (hidden
// temporary name, verified, never over anything); a name already taken at the destination gives the
// whole shot a new name ("_1", "_2"...) so RAW, JPEG and sidecar stay together. Metadata goes on the
// COPIES through FileOperations.writeMetadata (the usual verified writer).

import Foundation

struct IngestSettings {
    var source = ""
    var destination = ""
    var secondDestination = ""          // "" = no backup copy
    var folderTemplate = ""             // "" = straight into the destination
    var runSeqText = "001"
    var renameTemplate = ""             // "" = keep the names
    var shotSeqText = "0001"
    var template: TemplateValues? = nil // metadata written to the copies
    var skipIngested = true
    var onlyPictures = false            // pictures (and their sidecars) only; else every file
    var eject = false
    /// Delete the card's files after a run where EVERYTHING was copied and checked (see IngestEngine.erase).
    var eraseCard = false

    /// The metadata template, as plain values (Core has no Prefs).
    struct TemplateValues {
        var values: [MetaField: String] = [:]
        var ticked = Set<MetaField>()
        var modes: [MetaField: MetaTemplate.Mode] = [:]
        var rating = 0                  // 0 leave, 1 none, 2... = 1... stars
    }
}

struct IngestFile {
    let path: String
    let rel: String
    let size: Int64
    let mtime: Int
    var name: String { return Paths.lastComponent(path) }
    var ext: String { return (name as NSString).pathExtension }
}

struct IngestShot {
    let dirRel: String
    let stem: String
    var files: [IngestFile]
    /// The RAW if there is one, else the first picture, else the first file.
    var primary: IngestFile {
        return files.first { PhotoFormats.isRaw($0.name) } ?? files.first { PhotoFormats.isImage($0.name) } ?? files[0]
    }
    var bytes: Int64 { return files.reduce(0) { $0 + $1.size } }
}

/// The shots on the card already copied (kept in PhotoLab's folder, never on the card).
final class IngestJournal {
    private(set) var done: Set<String> = []
    /// Review #21 (alpha.123): the same keys oldest first (the file's order), so trimming drops the oldest.
    private var order: [String] = []
    private let file: String
    private let files: AppFiles
    static var limit = 200_000

    init(files: AppFiles, name: String = "ingested.txt") {
        self.files = files
        file = Paths.join(files.supportDir, name)
        if let t = try? String(contentsOfFile: file, encoding: .utf8) {
            for k in t.components(separatedBy: "\n") where !k.isEmpty && done.insert(k).inserted { order.append(k) }
        }
    }

    /// One line per file: card id, path on the card, size, date (FAT dates: to 2 s).
    static func key(_ card: String, _ f: IngestFile) -> String {
        return "\(card)\t\(f.rel)\t\(f.size)\t\(f.mtime / 2)"
    }

    func isDone(_ card: String, _ f: IngestFile) -> Bool { return isDoneLocked(card, f) }

    private let lock = NSLock()

    func isDoneLocked(_ card: String, _ f: IngestFile) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return done.contains(IngestJournal.key(card, f))
    }

    func mark(_ card: String, _ fs: [IngestFile]) {
        lock.lock(); defer { lock.unlock() }
        for f in fs {
            let k = IngestJournal.key(card, f)
            if done.insert(k).inserted { order.append(k) }
        }
        // Newest last; the list stays small enough (the oldest dropped past 200,000 files).
        if order.count > IngestJournal.limit {
            order.removeFirst(order.count - IngestJournal.limit)
            done = Set(order)
        }
        _ = files.writeText(order.joined(separator: "\n") + "\n", to: file)
    }
}

enum IngestPlan {
    /// "007" -> (7, 3); "12" -> (12, 0).
    static func seq(_ text: String, fallback: Int = 1) -> (value: Int, width: Int) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let v = Int(t), v >= 0 else { return (fallback, 0) }
        return (v, t.hasPrefix("0") && t.count > 1 ? t.count : 0)
    }

    static func format(_ v: Int, _ w: Int) -> String {
        let s = String(v)
        return s.count >= w ? s : String(repeating: "0", count: w - s.count) + s
    }

    /// One part of a path: no "/", ":" or control characters, no leading / trailing dots or spaces.
    static func clean(_ s: String) -> String {
        var o = ""
        for u in s.unicodeScalars {
            if u == "/" || u == ":" || u.value < 32 || u == "\\" { o.append("-") } else { o.unicodeScalars.append(u) }
        }
        o = o.trimmingCharacters(in: .whitespaces)
        while o.hasPrefix(".") { o.removeFirst() }
        while o.hasSuffix(".") { o.removeLast() }
        return o.isEmpty ? "_" : o
    }

    /// A rendered template as path parts ("a/b/c" -> [a, b, c]), each cleaned, empty parts dropped.
    static func parts(_ rendered: String) -> [String] {
        return rendered.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { clean($0) }
    }

    /// Group files into shots by folder and name without extension; sorted by folder, then name.
    static func shots(_ files: [IngestFile], onlyPictures: Bool) -> [IngestShot] {
        var byKey: [String: IngestShot] = [:]
        var order: [String] = []
        for f in files {
            let dir = (f.rel as NSString).deletingLastPathComponent
            var stem = (f.name as NSString).deletingPathExtension
            // "DSC_1.NEF.xmp" belongs with DSC_1.NEF.
            if Paths.fileExtension(f.name).lowercased() == "xmp" && stem.contains(".") { stem = (stem as NSString).deletingPathExtension }
            let k = dir + "\u{0}" + stem.lowercased()
            if byKey[k] == nil { byKey[k] = IngestShot(dirRel: dir, stem: stem, files: []); order.append(k) }
            byKey[k]!.files.append(f)
        }
        var out: [IngestShot] = []
        for k in order.sorted() {
            guard let s = byKey[k] else { continue }
            if onlyPictures && !s.files.contains(where: { PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }) { continue }
            out.append(s)
        }
        return out
    }

    /// Where one shot goes and under what name (without extension), from the shot's values.
    /// `runSeq`: this run's number; `shotSeq`: this shot's.
    static func target(_ shot: IngestShot, settings s: IngestSettings, rec: [String: Any], typed: [MetaField: String],
                       runSeq: Int, runWidth: Int, shotSeq: Int, shotWidth: Int, now: Date) -> (dirParts: [String], stem: String) {
        var folderT = MetaTemplate(typed: typed, now: now)
        folderT.seqStart = runSeq
        folderT.seqWidth = runWidth
        var shotT = MetaTemplate(typed: typed, now: now)
        shotT.seqStart = shotSeq
        shotT.seqWidth = shotWidth
        let p = shot.primary.path
        var dir: [String] = []
        if !s.folderTemplate.trimmingCharacters(in: .whitespaces).isEmpty {
            dir = parts(folderT.render(s.folderTemplate, rec: rec, path: p, seq: runSeq))
        }
        var stem = shot.stem
        if !s.renameTemplate.trimmingCharacters(in: .whitespaces).isEmpty {
            var r = parts(shotT.render(s.renameTemplate, rec: rec, path: p, seq: shotSeq))
            if let last = r.popLast() {
                dir += r
                // {filename} ends with the shot's own extension: dropped (the extensions are added per file).
                let e = (last as NSString).pathExtension.lowercased()
                stem = !e.isEmpty && shot.files.contains(where: { $0.ext.lowercased() == e }) ? (last as NSString).deletingPathExtension : last
            }
        }
        return (dir, stem)
    }
}

/// One ingest run, on a background queue. Callbacks come on that queue.
final class IngestEngine {
    let settings: IngestSettings
    let ops: FileOperations
    let journal: IngestJournal
    var onProgress: ((_ done: Int, _ total: Int, _ bytesDone: Int64, _ bytesTotal: Int64, _ current: String) -> Void)?
    var onLog: ((String) -> Void)?
    /// alpha.61: after each shot, the folders its copies landed in (for notices; no reads).
    var onLanded: (([String]) -> Void)?
    /// Review #26 (alpha.123): how the template is written on the copies - in the app, through its one
    /// metadata queue (never two writes on one file at once); nil = straight through `ops`.
    var writeMetadata: (([(image: String, change: MetaChange)]) -> BatchReport)?
    private(set) var cancelled = false
    private let lock = NSLock()

    struct Result {
        var copied = 0, skipped = 0
        var failures: [String] = []
        var firstFolder = ""
        var nextRunSeq = "", nextShotSeq = ""
        var cancelled = false
        var notCopied = 0, metadataProblems = 0, lastShot = 0, erased = 0
        var erasable: [Copied] = []
        var eraseNote = ""
    }

    init(settings: IngestSettings, ops: FileOperations, journal: IngestJournal) {
        self.settings = settings
        self.ops = ops
        self.journal = journal
    }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    private func log(_ s: String) { onLog?(s) }

    /// Every file under the source (hidden ones and the card's system folders left out).
    static func scan(_ root: String) -> [IngestFile] {
        var out: [IngestFile] = []
        let fm = FileManager.default
        guard let en = fm.enumerator(atPath: root) else { return out }
        while let rel = en.nextObject() as? String {
            let name = Paths.lastComponent(rel)
            if name.hasPrefix(".") || rel.components(separatedBy: "/").contains(where: { $0.hasPrefix(".") }) {
                if (en.fileAttributes?[.type] as? FileAttributeType) == .typeDirectory { en.skipDescendants() }
                continue
            }
            guard let a = en.fileAttributes, (a[.type] as? FileAttributeType) == .typeRegular else { continue }
            let size = (a[.size] as? NSNumber)?.int64Value ?? 0
            if size <= 0 { continue }
            let mt = Int((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
            out.append(IngestFile(path: Paths.join(root, rel), rel: rel, size: size, mtime: mt))
        }
        return out
    }

    /// Destination names planned by every ingest running now (several cards at once), lowercased.
    private static let reserveLock = NSLock()
    private static var reserved = Set<String>()

    /// Run it. `cardID`: the source volume's identity (for "already ingested"). `records`: each shot's
    /// values for the variables (read by the caller, ExifTool), keyed by the primary's path.
    /// `runSeq`: the run number (several cards ingested together share one); `allocateShot`: the next
    /// shot number, shared by the cards being ingested together (nil: counted here from the settings).
    func run(shots all: [IngestShot], cardID: String, records: [String: [String: Any]],
             runSeq: (value: Int, width: Int)? = nil, allocateShot: (() -> Int)? = nil) -> Result {
        var res = Result()
        let s = settings
        let shots = s.skipIngested ? all.filter { sh in !sh.files.allSatisfyCompat { journal.isDone(cardID, $0) } } : all
        res.skipped = all.count - shots.count
        if res.skipped > 0 { log("\(res.skipped) shot(s) were ingested before: skipped") }
        let total = shots.count
        let bytesTotal = shots.reduce(Int64(0)) { $0 + $1.bytes } * (s.secondDestination.isEmpty ? 1 : 2)
        var bytesDone: Int64 = 0
        let run = runSeq ?? IngestPlan.seq(s.runSeqText)
        var shot = IngestPlan.seq(s.shotSeqText)
        let typed = s.template.map { t in t.values.filter { !$0.value.isEmpty } } ?? [:]
        let now = Date()
        var mine = Set<String>()        // the names this run reserved (released at the end)
        defer {
            IngestEngine.reserveLock.lock()
            IngestEngine.reserved.subtract(mine)
            IngestEngine.reserveLock.unlock()
        }
        var metaT = MetaTemplate(typed: typed, now: now)
        metaT.seqWidth = shot.width
        metaT.total = total
        var failedShots = 0
        for (i, sh) in shots.enumerated() {
            if isCancelled { res.cancelled = true; break }
            if !FileManager.default.fileExists(atPath: s.source) {
                res.failures.append("The card (or folder) is not there any more: disconnected? \(total - i) shot(s) not copied.")
                failedShots += total - i
                break
            }
            let shotNo = allocateShot?() ?? shot.value
            let rec = records[sh.primary.path] ?? [:]
            let tgt = IngestPlan.target(sh, settings: s, rec: rec, typed: typed, runSeq: run.value, runWidth: run.width,
                                        shotSeq: shotNo, shotWidth: shot.width, now: now)
            onProgress?(i, total, bytesDone, bytesTotal, sh.primary.name)
            var ok = true
            var landed: [String] = []
            var copiesOf: [String: [String]] = [:]
            for dest in [s.destination, s.secondDestination] where !dest.isEmpty {
                let dir = tgt.dirParts.reduce(dest) { Paths.join($0, $1) }
                if res.firstFolder.isEmpty { res.firstFolder = dir }
                do { try ops.ensureFolders(dir) } catch {
                    res.failures.append("\(sh.primary.rel): the folder could not be made (\(error))")
                    ok = false
                    break
                }
                // A name taken there (or planned by another shot or another card being ingested now):
                // the whole shot gets "_1", "_2"... Checked and reserved in one step.
                func suffix(_ f: IngestFile) -> String {
                    // "DSC_1.NEF.xmp" keeps its double extension.
                    let inner = (f.name as NSString).deletingPathExtension
                    if f.ext.lowercased() == "xmp" && inner.contains(".") { return "." + (inner as NSString).pathExtension + "." + f.ext }
                    return f.ext.isEmpty ? "" : "." + f.ext
                }
                func isTaken(_ st: String) -> Bool {
                    return sh.files.contains { f in
                        let p = Paths.join(dir, st + suffix(f))
                        return IngestEngine.reserved.contains(p.lowercased()) || FileManager.default.fileExists(atPath: p)
                    }
                }
                IngestEngine.reserveLock.lock()
                var stem = tgt.stem
                if isTaken(stem) {
                    var n = 1
                    while isTaken("\(tgt.stem)_\(n)") { n += 1 }
                    stem = "\(tgt.stem)_\(n)"
                }
                for f in sh.files {
                    let k = Paths.join(dir, stem + suffix(f)).lowercased()
                    IngestEngine.reserved.insert(k)
                    mine.insert(k)
                }
                IngestEngine.reserveLock.unlock()
                if stem != tgt.stem { log("\(tgt.stem) is taken in \(Paths.lastComponent(dir)): \(stem) used") }
                var copies: [String] = []
                for f in sh.files {
                    if isCancelled { res.cancelled = true; ok = false; break }
                    let target = Paths.join(dir, stem + suffix(f))
                    do {
                        let final = try ops.copyVerified(f.path, to: target)
                        copies.append(final)
                        copiesOf[f.path, default: []].append(final)
                        bytesDone += f.size
                        onProgress?(i, total, bytesDone, bytesTotal, f.name)
                    } catch {
                        res.failures.append("\(f.rel): not copied (\(error))")
                        ok = false
                    }
                }
                if !ok { break }
                landed += copies
                // The metadata template, on the copies (pictures; the writer looks after sidecars).
                if let t = s.template {
                    let pics = copies.filter { PhotoFormats.isImage(Paths.lastComponent($0)) && !PhotoFormats.isSidecar(Paths.lastComponent($0)) }
                    var items: [(image: String, change: MetaChange)] = []
                    var problem: String? = nil
                    for p in pics {
                        var c = MetaChange()
                        if t.rating >= 1 { c.rating = t.rating - 1 }
                        for f in MetaField.all where t.ticked.contains(f) {
                            guard let out = metaT.value(f, template: t.values[f] ?? "", mode: t.modes[f] ?? .replace, rec: rec, path: p, seq: shotNo) else { continue }
                            if problem == nil, let pr = f.problem(out) { problem = pr }
                            c.set[f] = out
                        }
                        if !c.isEmpty { items.append((image: p, change: c)) }
                    }
                    if let pr = problem {
                        res.failures.append("\(sh.primary.rel): metadata not written (\(pr))")
                        res.metadataProblems += 1
                    } else if !items.isEmpty {
                        let r = writeMetadata?(items) ?? ops.writeMetadata(items)
                        for f in r.failed { res.failures.append("\(Paths.lastComponent(f.path)): metadata not written (\(f.error.description))") }
                        res.metadataProblems += r.failed.count
                        // Review #7 (alpha.123): nothing written and nothing failed (ExifTool not there, stopped):
                        // the template is not on these copies - a problem, so the card is not erased.
                        if r.done.isEmpty && r.unchanged.isEmpty && r.failed.isEmpty {
                            res.failures.append("\(sh.primary.rel): metadata not written" + (r.notes.first.map { " (\($0))" } ?? ""))
                            res.metadataProblems += items.count
                        }
                    }
                }
            }
            if !landed.isEmpty { onLanded?(Array(Set(landed.map { Paths.parent($0) })).sorted()) }
            if ok {
                journal.mark(cardID, sh.files)
                res.copied += 1
                if allocateShot == nil { shot.value += 1 }
                res.lastShot = shotNo
                for f in sh.files {
                    res.erasable.append(IngestEngine.Copied(path: f.path, size: f.size, mtime: f.mtime, copies: copiesOf[f.path] ?? []))
                }
            } else {
                failedShots += 1
                if !res.cancelled { log("\(sh.primary.rel): not completely copied (\(landed.count) file(s) landed) - it is not marked as ingested") }
            }
            if res.cancelled { break }
        }
        res.notCopied = failedShots + (res.cancelled ? max(0, total - res.copied - failedShots) : 0)
        onProgress?(total, total, bytesDone, bytesTotal, "")
        res.nextRunSeq = IngestPlan.format(run.value + (res.copied > 0 ? 1 : 0), run.width)
        res.nextShotSeq = IngestPlan.format(allocateShot == nil ? shot.value : res.lastShot + 1, shot.width)
        if s.eraseCard { erase(&res) }
        return res
    }

    struct Copied { let path: String; let size: Int64; let mtime: Int; let copies: [String] }

    /// Erase the card - only after a run where every shot was copied and checked, every metadata write
    /// worked, nothing was stopped and the card is still there. Anything else: the card stays as it is,
    /// and the result says why.
    private func erase(_ res: inout Result) {
        var why: [String] = []
        if res.cancelled { why.append("the ingest was stopped") }
        if res.notCopied > 0 { why.append("\(res.notCopied) shot(s) were not copied") }
        if !res.failures.isEmpty { why.append("there were \(res.failures.count) problem(s)") }
        if res.copied == 0 { why.append("nothing was copied") }
        if !FileManager.default.fileExists(atPath: settings.source) { why.append("the card is not there any more") }
        if !why.isEmpty {
            res.eraseNote = "The card was NOT erased: " + why.joined(separator: ", ") + "."
            return
        }
        let r = ops.eraseIngested(res.erasable.map { ($0.path, $0.size, $0.mtime, $0.copies) })
        res.erased = r.done.count
        if r.failed.isEmpty {
            res.eraseNote = "The card was erased: \(r.done.count) file(s) deleted after their copies were checked."
                + (res.skipped > 0 ? " \(res.skipped) shot(s) ingested before were left on it." : "")
        } else {
            res.eraseNote = "The card was erased only in part: \(r.done.count) deleted, \(r.failed.count) left on the card ("
                + (r.failed.first.map { "\(Paths.lastComponent($0.path)): \($0.error.description)" } ?? "") + ")."
        }
    }
}
