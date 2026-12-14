// FREngine.swift - File Router plugin: the routing engine, ported from the File Router app's
// router/engine.py. One background job per drop:
//   scan -> read metadata (PhotoLab's ExifTool) -> check required fields -> destinations -> sign in to
//   Elvis -> check folders -> collections and duplicates -> (dry run: stop and show the plan) -> upload
//   one file at a time, linking each to its collection -> done -> open the next tool
// Shortcut zones copy into a folder instead, through PhotoLab's checked copy (host.files.copy).
// Whenever something needs a decision the job pauses (a "halt") and waits for the user's choice.
// Nothing is uploaded until every check has passed.

import Foundation

struct FRFile {
    let path: String
    let name: String
    let ext: String
    let size: Int64
    let rel: String
    let unit: Int?
    /// The folders it sits in (the dropped folder, then its subfolders), for exempt folders.
    let whereIn: [String]
    let image: Bool
    let video: Bool
}

final class FRUnit {
    let kind: String          // "folder" / "file"
    let src: String
    let name: String
    var dirs: [String]
    var files: [FRFile] = []
    var skip = false
    var dest = ""
    var base = ""
    var fileDated = 0
    init(kind: String, src: String, name: String, dirs: [String]) { self.kind = kind; self.src = src; self.name = name; self.dirs = dirs }
}

final class FRGroup {
    var key: String
    var folder: String
    var collection: String
    var conforming: Bool
    var files: [FRFile]
    var categoryFolder: String?
    var year: String?
    var fileDated: Int?
    var followers: Int?
    var mirror = false
    var unit: Int?
    var base: String?
    var copy = false
    var renamed: Bool?
    var folderNew: Bool?
    var folderPendingCreate = false
    var collectionID: String?
    var members = Set<String>()
    var dups: [String: String] = [:]
    var dupsKnown = false
    var collectionNew: Bool?
    var planned: Int?
    var uploaded: Int?, skipped: Int?, copies: Int?, replaced: Int?, failed: Int?
    /// alpha.164: the Elvis ids of the files this run put (or found, resuming) in this group
    var ids: [String] = []

    init(key: String, folder: String, collection: String, conforming: Bool, files: [FRFile]) {
        self.key = key; self.folder = folder; self.collection = collection; self.conforming = conforming; self.files = files
    }

    func publicDict() -> J {
        var d: J = ["key": key, "folder": folder, "collection": collection, "conforming": conforming,
                    "files": files.count, "duplicates": dups.count]
        if let v = categoryFolder { d["category_folder"] = v }
        if let v = year { d["year"] = v }
        if let v = fileDated { d["file_dated"] = v }
        if let v = followers { d["followers"] = v }
        if mirror { d["mirror"] = true }
        if let v = unit { d["unit"] = v }
        if let v = base { d["base"] = v }
        if copy { d["copy"] = true }
        if let v = renamed { d["renamed"] = v }
        if let v = folderNew { d["folder_new"] = v }
        if folderPendingCreate { d["folder_pending_create"] = true }
        if let v = collectionID { d["collection_id"] = v }
        if let v = collectionNew { d["collection_new"] = v }
        if let v = planned { d["planned"] = v }
        if let v = uploaded { d["uploaded"] = v }
        if let v = skipped { d["skipped"] = v }
        if let v = copies { d["copies"] = v }
        if let v = replaced { d["replaced"] = v }
        if let v = failed { d["failed"] = v }
        return d
    }
}

/// What the engine needs from the plugin around it (PhotoLab's services, the window); a stand-in in the self-test.
protocol FRServices: AnyObject {
    /// Metadata of these files: [path: ExifTool record].
    func readMeta(_ paths: [String]) throws -> [String: J]
    /// (user name, password) - asks the user when needed.
    func credential(name: String, purpose: String, reenter: Bool, message: String?) throws -> (String, String)
    func makeElvis(_ server: String) throws -> FRElvisAPI
    /// PhotoLab's checked copy; the result as host.files.copy answers it. `progress(bytes)` on another thread.
    func copy(_ sources: [String], into: String, conflict: String, progress: @escaping (Int64) -> Void, cancelled: @escaping () -> Bool) -> J
    func makeFolders(_ paths: [String]) throws
    func writeShared(_ path: String, _ text: String) -> Bool
    func openTarget(_ params: J) -> J
    func emit(_ job: J)
    func log(_ text: String, warn: Bool)
    func attention(_ on: Bool)
    func foldersChanged(_ folders: [String])
}

struct FRStop: Error {}
struct FRJobError: Error { let message: String; init(_ m: String) { message = m } }

final class FRJob {
    let id = "j" + FR.shortID()
    var zone: J
    let paths: [String]
    var files: [FRFile] = []
    var images: [FRFile] = []
    var units: [FRUnit] = []
    var mkdirs: [String] = []
    var xmps: [FRFile] = []
    var ignored: [String] = []
    var groups: [FRGroup] = []
    var stage = "checking"
    var step = "Starting"
    var summary: J?
    var dryRun: Bool
    var bytesTotal: Int64 = 0
    var bytesDone: Int64 = 0
    var current: J?
    let started = Date()
    var log: [String] = []
    var dupPolicy = "none"
    /// alpha.158 (Turnover): dropped subfolders whose files go into a collection of their own, inside the job's
    /// collection and named like the subfolder (alpha.159), so the folder structure is kept in Elvis.
    var subCollections: [(path: String, name: String)] = []
    var subIDs: [String: String] = [:]
    /// alpha.160 (Turnover): an Elvis folder the user chose instead of the planned one (collections keep their names).
    var folderOverride: String?
    /// alpha.163 (user): the job's selects folder ("02 Selects"; Turnover passes its own name) - files in it may lack
    /// metadata when the user confirms it as intentional; those files then go with the rest of the drop.
    var selectsName = "02 Selects"
    var intentional = Set<String>()
    // alpha.164 (user): safeties
    var noReplace = false                         // archive: "Replace with new versions" not offered
    var options: J = [:]                          // as started (kept in the run record)
    var resumeIDs = Set<String>()                 // ids a stopped earlier run of this drop already put in Elvis
    var resumeSkip = Set<String>()                // files of this drop found among them
    var takenPolicy: String?                      // someone else uploaded a name meanwhile: "skip" / "copy" for the rest

    // shared with other threads (the window's commands)
    private let lock = NSLock()
    private var _halt: J?
    private var _choice: String?
    private var _cancelled = false
    private var _snapshot: J = [:]
    let wake = DispatchSemaphore(value: 0)

    init(zone: J, paths: [String], dryRun: Bool) { self.zone = zone; self.paths = paths; self.dryRun = dryRun }

    var halt: J? { get { lock.lock(); defer { lock.unlock() }; return _halt } set { lock.lock(); _halt = newValue; lock.unlock() } }
    var choice: String? { get { lock.lock(); defer { lock.unlock() }; return _choice } set { lock.lock(); _choice = newValue; lock.unlock() } }
    var cancelled: Bool { get { lock.lock(); defer { lock.unlock() }; return _cancelled } set { lock.lock(); _cancelled = newValue; lock.unlock() } }
    var snapshot: J { lock.lock(); defer { lock.unlock() }; return _snapshot }
    var isShortcut: Bool { return FR.str(zone["mode"]) == "shortcut" }

    /// Built on the job's own thread only.
    func makeSnapshot() -> J {
        var j: J = ["job": id, "zone": FR.str(zone["name"]), "stage": stage, "step": step, "halt": halt ?? NSNull(),
                    "dry_run": dryRun, "files": files.count, "ignored": Array(ignored.prefix(50)),
                    "groups": groups.map { $0.publicDict() }, "bytes_total": bytesTotal, "bytes_done": bytesDone,
                    "current": current ?? NSNull(), "summary": summary ?? NSNull(), "log": Array(log.suffix(12)),
                    "action": isShortcut ? "copy" : "upload"]
        if j["halt"] == nil { j["halt"] = NSNull() }
        lock.lock(); _snapshot = j; lock.unlock()
        return j
    }
}

final class FREngine {
    static let historyKeep = 200
    let services: FRServices
    private var _settings: J
    private let settingsLock = NSLock()
    /// Read by the job's thread while the window may save new ones.
    var settings: J {
        get { settingsLock.lock(); defer { settingsLock.unlock() }; return _settings }
        set { settingsLock.lock(); _settings = newValue; settingsLock.unlock() }
    }
    private var jobs: [String: FRJob] = [:]
    private let lock = NSLock()
    /// PhotoLab alpha.96 (user): drops made while one is being routed wait here and start by themselves,
    /// one after the other, in the order they were dropped.
    private var waiting: [(zone: J, paths: [String], options: J)] = []
    private var elvis: FRElvisAPI?

    init(services: FRServices, settings: J) { self.services = services; _settings = settings }

    // MARK: Public API (any thread)

    /// options (alpha.158): "sub_collections": [{path, name}] - see FRJob.subCollections.
    func start(_ zoneID: String, _ paths: [String], options: J = [:]) throws -> J {
        // alpha.164 (user): the same drop twice on this Mac (running or waiting) is refused
        let key = Set(paths.map { FR.normpath($0) })
        lock.lock()
        let twice = jobs.values.contains { j in
            !["done", "error", "cancelled"].contains(FR.str(j.snapshot["stage"])) && FR.str(j.zone["id"]) == zoneID && Set(j.paths.map { FR.normpath($0) }) == key
        } || waiting.contains { FR.str($0.zone["id"]) == zoneID && Set($0.paths.map { FR.normpath($0) }) == key }
        lock.unlock()
        if twice { throw FRSettingsError("That is already being routed (or waiting) on this Mac. Nothing new was started.") }
        return try startChecked(zoneID, paths, options: options)
    }

    private func startChecked(_ zoneID: String, _ paths: [String], options: J) throws -> J {
        guard let zone = (settings["zones"] as? [J] ?? []).first(where: { FR.str($0["id"]) == zoneID }) else {
            throw FRJobError("That drop zone no longer exists.")
        }
        lock.lock()
        let busy = jobs.values.contains { ["checking", "halted", "uploading", "dry_run"].contains(FR.str($0.snapshot["stage"])) || $0.snapshot.isEmpty }
            || !waiting.isEmpty
        if busy {
            waiting.append((zone, paths, options))
            let n = waiting.count
            let cur = jobs.values.max(by: { $0.started < $1.started })
            lock.unlock()
            services.log("I-FROUTER-2 a drop is waiting its turn (\(n) waiting)", warn: false)
            if let c = cur { emit(c) }          // the page shows the waiting drops
            return ["queued": n, "zone": FR.str(zone["name"]), "files": paths.count] as J
        }
        let job = FRJob(zone: zone, paths: paths, dryRun: FR.truthy(settings["dry_run"]))
        FREngine.apply(options, to: job)
        jobs[job.id] = job
        lock.unlock()
        return launch(job)
    }

    private static func apply(_ options: J, to job: FRJob) {
        job.subCollections = (options["sub_collections"] as? [Any] ?? []).compactMap { $0 as? J }.compactMap { o in
            let p = FR.normpath(FR.str(o["path"])), n = FR.strip(FR.str(o["name"])).replacingOccurrences(of: "/", with: "-")
            return p.isEmpty || n.isEmpty ? nil : (path: p, name: n)
        }.sorted { $0.path.count > $1.path.count }          // the deepest first: a file belongs to the closest one
        let o = FRConfig.normPath(options["folder"])
        job.folderOverride = o.isEmpty ? nil : o
        let sn = FR.strip(FR.str(options["selects_name"]))
        if !sn.isEmpty { job.selectsName = sn }
        job.noReplace = FR.truthy(options["no_replace"])
        job.options = options
    }

    private func launch(_ job: FRJob) -> J {
        let first = withQueue(job.makeSnapshot())
        let t = Thread { [weak self] in
            self?.run(job)
            self?.startNext()
        }
        t.name = "FileRouter job"
        t.start()
        return first
    }

    /// The next waiting drop, once the one before has finished (done, cancelled or stopped).
    private func startNext() {
        lock.lock()
        guard !waiting.isEmpty else { lock.unlock(); return }
        let w = waiting.removeFirst()
        // the zone as it is now (settings may have been saved meanwhile); gone: that drop is skipped
        let zone = (settings["zones"] as? [J] ?? []).first(where: { FR.str($0["id"]) == FR.str(w.zone["id"]) })
        guard let z = zone else {
            lock.unlock()
            services.log("W-FROUTER-3 a waiting drop was skipped: its drop zone no longer exists", warn: true)
            startNext()
            return
        }
        let job = FRJob(zone: z, paths: w.paths, dryRun: FR.truthy(settings["dry_run"]))
        FREngine.apply(w.options, to: job)
        jobs[job.id] = job
        lock.unlock()
        services.log("I-FROUTER-3 the next waiting drop starts", warn: false)
        _ = launch(job)
    }

    /// The waiting drops, for the page: [{zone, files}].
    private func withQueue(_ s: J) -> J {
        var s = s
        lock.lock()
        s["queued"] = waiting.map { ["zone": FR.str($0.zone["name"]), "files": $0.paths.count] as J }
        lock.unlock()
        return s
    }

    func clearQueue() -> J {
        lock.lock(); let n = waiting.count; waiting.removeAll(); let cur = jobs.values.max(by: { $0.started < $1.started }); lock.unlock()
        if n > 0 { services.log("I-FROUTER-4 \(n) waiting drop(s) removed", warn: false) }
        if let c = cur { emit(c) }
        return ["ok": true, "removed": n] as J
    }

    var queuedCount: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }

    func resolve(_ jobID: String, _ choice: String) throws -> J {
        lock.lock(); let job = jobs[jobID]; lock.unlock()
        guard let j = job, let h = j.halt else { throw FRJobError("Nothing is waiting for a decision.") }
        guard (h["choices"] as? [J] ?? []).contains(where: { FR.str($0["id"]) == choice }) else { throw FRJobError("Unknown choice.") }
        j.choice = choice
        j.halt = nil
        j.wake.signal()
        return ["ok": true]
    }

    func cancel(_ jobID: String) -> J {
        lock.lock(); let job = jobs[jobID]; lock.unlock()
        if let j = job {
            j.cancelled = true
            if j.halt != nil { j.choice = "cancel"; j.halt = nil; j.wake.signal() }
        }
        return ["ok": true]
    }

    func current() -> J? {
        lock.lock(); defer { lock.unlock() }
        guard let j = jobs.values.max(by: { $0.started < $1.started }) else { return nil }
        var s = j.snapshot
        s["queued"] = waiting.map { ["zone": FR.str($0.zone["name"]), "files": $0.paths.count] as J }
        return s
    }

    var busy: Bool {
        guard let c = current() else { return false }
        return !["done", "error", "cancelled"].contains(FR.str(c["stage"])) || queuedCount > 0
    }

    static var historyPath: String { return FR.join(FRConfig.dataDir, "history.jsonl") }

    func history() -> [J] {
        guard let d = FRConfig.read(FREngine.historyPath), let text = String(data: d, encoding: .utf8) else { return [] }
        var out: [J] = []
        for line in text.split(separator: "\n") {
            if let o = FR.parse(String(line)) as? J { out.append(o) }
        }
        return Array(out.suffix(50).reversed())
    }

    // MARK: Helpers

    private func emit(_ job: FRJob) { services.emit(withQueue(job.makeSnapshot())) }

    private func say(_ job: FRJob, _ step: String) {
        job.step = step
        job.log.append(FR.now("HH:mm:ss ") + step)
        emit(job)
    }

    /// Pauses the job until the user chooses. Returns the choice id ("cancel" cancels).
    @discardableResult
    private func ask(_ job: FRJob, _ kind: String, _ title: String, _ message: String, _ choices: [J], _ items: [J] = []) throws -> String {
        job.choice = nil
        job.halt = ["kind": kind, "title": title, "message": message, "items": Array(items.prefix(500)),
                    "more": max(0, items.count - 500), "choices": choices]
        job.stage = "halted"
        services.attention(true)
        emit(job)
        job.wake.wait()
        let choice = job.choice ?? "cancel"
        job.halt = nil
        job.stage = "checking"      // as the app: callers that were uploading set it back
        services.attention(false)
        if choice == "cancel" || job.cancelled { throw FRStop() }
        return choice
    }

    private func checkCancel(_ job: FRJob) throws {
        if job.cancelled { throw FRStop() }
    }

    private func closeChoice() -> [J] { return [["id": "cancel", "label": "Close", "primary": true]] }

    // MARK: The job

    private func run(_ job: FRJob) {
        do {
            if job.isShortcut { try runShortcut(job); return }
            // alpha.164: an earlier run of this same drop that stopped - what it put in Elvis is skipped without questions
            if let r = FREngine.runRecord(), FR.str(r["zone"]) == FR.str(job.zone["id"]),
               Set((r["paths"] as? [Any] ?? []).map { FR.normpath(FR.str($0)) }) == Set(job.paths.map { FR.normpath($0) }) {
                job.resumeIDs = Set((r["ids"] as? [Any] ?? []).map { FR.str($0) })
            }
            try scan(job)
            let metas = try readMetadata(job)
            try checkMetadata(job, metas)
            try destinations(job, metas)
            if let o = job.folderOverride, !foldersMode(job) {
                for g in job.groups { g.folder = o; g.categoryFolder = nil; g.conforming = false }
                say(job, "Destination chosen in Turnover: \(o)")
            }
            try connect(job)
            try folders(job)
            try collectionsAndDuplicates(job)
            if job.dryRun {
                job.stage = "dry_run"
                say(job, "Dry run finished. Nothing was uploaded.")
                let c = try ask(job, "dry_run", "Dry run: nothing was uploaded",
                                "This is where every file would go. Upload for real now, or close and adjust settings.",
                                [["id": "upload", "label": "Upload now", "primary": true], ["id": "cancel", "label": "Close"]])
                if c == "upload" {
                    job.dryRun = false
                    try collectionsAndDuplicates(job, recheck: true)
                }
            }
            try upload(job)
            finish(job)
        } catch is FRStop {
            if job.summary == nil {
                job.summary = ["title": "Cancelled", "text": "Nothing more was \(job.isShortcut ? "copied" : "uploaded").",
                               "uploaded": job.groups.reduce(0) { $0 + ($1.uploaded ?? 0) }]
            }
            record(job, "cancelled")
            job.stage = "cancelled"
            say(job, "Cancelled.")
        } catch {
            let msg = (error as? FRJobError)?.message ?? (error as? FRElvisError)?.message ?? (error as? FRSettingsError)?.message ?? "\(error)"
            services.log("E-FROUTER-1 a drop stopped with an error (\(job.isShortcut ? "shortcut" : "Elvis") zone)", warn: true)
            job.summary = ["title": "Something went wrong", "text": msg]
            record(job, "error")
            job.stage = "error"
            say(job, "Stopped: \(msg)")
        }
        services.attention(job.stage == "error")
    }

    // MARK: Shortcut zones: copy into a folder

    private static func isDir(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }

    private static func lexists(_ p: String) -> Bool {
        return (try? FileManager.default.attributesOfItem(atPath: p)) != nil
    }

    private static func fileInfo(_ p: String) -> (isFile: Bool, isLink: Bool, size: Int64)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: p) else { return nil }
        let t = a[.type] as? FileAttributeType
        return (t == .typeRegular, t == .typeSymbolicLink, (a[.size] as? NSNumber)?.int64Value ?? 0)
    }

    /// os.walk(top), sorted, top first: (relative dir, subfolder names, file names). `hidden` false skips
    /// folders starting with "." (and the caller skips such files).
    private static func walk(_ top: String, hidden: Bool) -> [(String, [String], [String])] {
        var out: [(String, [String], [String])] = []
        var stack = [""]
        while let rel = stack.popLast() {
            let dir = rel.isEmpty ? top : FR.join(top, rel)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            var dirs: [String] = [], files: [String] = []
            for n in names.sorted() {
                let p = FR.join(dir, n)
                var isD: ObjCBool = false
                let linkInfo = try? FileManager.default.attributesOfItem(atPath: p)
                if (linkInfo?[.type] as? FileAttributeType) != .typeSymbolicLink, FileManager.default.fileExists(atPath: p, isDirectory: &isD), isD.boolValue {
                    if hidden || !n.hasPrefix(".") { dirs.append(n) }
                } else {
                    files.append(n)
                }
            }
            out.append((rel, dirs, files))
            for d in dirs.reversed() { stack.append(rel.isEmpty ? d : rel + "/" + d) }
        }
        return out
    }

    private func runShortcut(_ job: FRJob) throws {
        // alpha.161: Turnover's archive step may have chosen another folder than the zone's
        let dest = FRConfig.expandLocal(job.folderOverride ?? FR.str(job.zone["path"]))
        if job.folderOverride != nil { say(job, "Folder chosen in Turnover: \(dest)") }
        say(job, "Looking at the dropped items")
        for raw in job.paths {
            let p = FR.normpath(raw)
            let name = FR.base(p)
            let idx = job.units.count
            let unit: FRUnit
            if FREngine.isDir(p) {
                unit = FRUnit(kind: "folder", src: p, name: name, dirs: [""])
                for (rel, _, fs) in FREngine.walk(p, hidden: true) {
                    if !rel.isEmpty { unit.dirs.append(rel) }
                    for f in fs {
                        let fp = FR.join(rel.isEmpty ? p : FR.join(p, rel), f)
                        if let i = FREngine.fileInfo(fp), i.isFile || i.isLink {
                            unit.files.append(FRFile(path: fp, name: f, ext: FR.ext(f), size: i.isFile ? i.size : 0, rel: rel, unit: idx,
                                                     whereIn: [], image: false, video: false))
                        }
                    }
                }
            } else if let i = FREngine.fileInfo(p), i.isFile {
                unit = FRUnit(kind: "file", src: p, name: name, dirs: [])
                unit.files = [FRFile(path: p, name: name, ext: FR.ext(name), size: i.size, rel: "", unit: idx, whereIn: [], image: false, video: false)]
            } else {
                job.ignored.append(name)
                continue
            }
            job.units.append(unit)
            job.files += unit.files
        }
        if job.units.isEmpty {
            try ask(job, "no_files", "Nothing to copy", "None of the dropped items could be found.", closeChoice(), job.ignored.map { ["name": $0] })
        }
        job.bytesTotal = job.files.reduce(0) { $0 + $1.size }
        say(job, "\(job.units.count) item(s): \(job.files.count) file(s), \(FR.humanSize(job.bytesTotal))")
        while !FREngine.isDir(dest) {
            try ask(job, "network", "The folder isn't available",
                    "“\(dest)” can't be found. If it's on a server, connect to it first (Finder > Go > Connect to Server…), then click Retry.",
                    [["id": "retry", "label": "Retry", "primary": true], ["id": "cancel", "label": "Cancel"]])
        }
        if !FileManager.default.isWritableFile(atPath: dest) {
            try ask(job, "folder_missing", "Can't copy into this folder", "You don't have permission to write to “\(dest)”.", closeChoice())
        }
        let real = (dest as NSString).resolvingSymlinksInPath
        let inside = job.units.filter { $0.kind == "folder" && (real + "/").hasPrefix(($0.src as NSString).resolvingSymlinksInPath + "/") }
        if !inside.isEmpty {
            try ask(job, "same_names", "A folder can't be copied into itself", "“\(dest)” is inside what was dropped.", closeChoice(),
                    inside.map { ["name": $0.name, "detail": $0.src] })
        }
        let there = job.units.filter { (FR.dir($0.src) as NSString).resolvingSymlinksInPath == real }
        if !there.isEmpty {
            try ask(job, "same_names", "Already in this folder", "These are already in “\(dest)”.", closeChoice(), there.map { ["name": $0.name] })
        }
        let clash = job.units.filter { FREngine.lexists(FR.join(dest, $0.name)) }
        var policy = "none"
        if !clash.isEmpty {
            policy = try ask(job, "duplicates", "\(clash.count) item(s) with the same name are already in the folder",
                             "Keep both adds a number to the new one (e.g. “Name 2”). Replace puts the existing file in the Trash and copies the new one; "
                             + "for a folder it copies into the existing one, replacing files with the same names. Nothing else in the folder is deleted.",
                             [["id": "keep", "label": "Keep both", "primary": true], ["id": "replace", "label": "Replace"],
                              ["id": "skip", "label": "Skip these"], ["id": "cancel", "label": "Cancel"]],
                             clash.map { ["name": $0.name + ($0.kind == "folder" ? "/" : ""), "detail": FREngine.isDir(FR.join(dest, $0.name)) ? "folder" : "file"] })
        }
        var taken = Set<String>()
        if policy == "keep" { taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: dest)) ?? []).map { $0.lowercased() }) }
        for u in job.units {
            u.skip = false
            var target = u.name
            if clash.contains(where: { $0 === u }) {
                if policy == "skip" { u.skip = true } else if policy == "keep" { target = FREngine.freeName(u.name, taken, folder: u.kind == "folder") }
            }
            taken.insert(target.lowercased())
            u.dest = FR.join(dest, target)
        }
        job.groups = job.units.map { u in
            let g = FRGroup(key: u.dest, folder: u.dest, collection: "", conforming: false, files: u.files)
            g.copy = true
            g.planned = u.skip ? 0 : u.files.count
            g.renamed = FR.base(u.dest) != u.name
            return g
        }
        job.bytesTotal = job.units.filter { !$0.skip }.reduce(0) { $0 + $1.files.reduce(0) { $0 + $1.size } }
        say(job, "Plan ready: \(job.groups.reduce(0) { $0 + ($1.planned ?? 0) }) file(s) to copy into \(dest)")
        if job.dryRun {
            job.stage = "dry_run"
            say(job, "Dry run finished. Nothing was copied.")
            try ask(job, "dry_run", "Dry run: nothing was copied", "This is where everything would go. Copy for real now, or close and adjust settings.",
                    [["id": "copy", "label": "Copy now", "primary": true], ["id": "cancel", "label": "Close"]])
            job.dryRun = false
        }
        try copyAll(job, policy: policy, dest: dest)
        finishShortcut(job, dest)
    }

    /// "Name 2", "Name 3"... (before the extension for a file), like the Finder's Keep Both.
    static func freeName(_ name: String, _ taken: Set<String>, folder: Bool) -> String {
        var stem = name, ext = ""
        let trimmed = String(name.drop(while: { $0 == "." }))
        if !folder, trimmed.contains("."), let dot = name.lastIndex(of: ".") {
            stem = String(name[..<dot]); ext = String(name[dot...])
        }
        var n = 2
        while taken.contains("\(stem) \(n)\(ext)".lowercased()) { n += 1 }
        return "\(stem) \(n)\(ext)"
    }

    /// alpha.158/159 (user): the sub-collection for a subfolder, named exactly like it, inside the job collection.
    /// Elvis keeps a collection made in a collection under the parent's path ("<folder>/<job>.collection/01 DNGs"),
    /// so the same name in another job's collection doesn't clash. Found (a drop run again) or made there; an
    /// Elvis that won't make it there gets it in a folder named after the job collection instead (W-FROUTER-8).
    /// Then put into the job collection once.
    private func subCollection(_ job: FRJob, _ elvis: FRElvisAPI, _ g: FRGroup, _ sub: String, parent: String) throws -> String {
        let inParent = g.folder + "/" + g.collection + ".collection"
        let perJob = g.folder + "/" + g.collection
        let key = inParent + "|" + sub
        if let id = job.subIDs[key] { return id }
        var id = try elvis.findCollection(inParent, sub)
        if id == nil { id = try elvis.findCollection(perJob, sub) }
        let found = id != nil
        if id == nil {
            say(job, "Creating collection \(sub) in \(g.collection)")
            do {
                id = try elvis.createCollection(inParent, sub)
            } catch let e as FRElvisError where e.kind != "auth" && e.kind != "network" && e.kind != "cancelled" {
                services.log("W-FROUTER-8 Elvis would not make a collection inside the collection: made in a folder named after it", warn: true)
                do { try elvis.createFolder(perJob) } catch let f as FRElvisError { if !f.message.lowercased().contains("exist") { throw f } }
                id = try elvis.createCollection(perJob, sub)
            }
        }
        if !found || !g.members.contains(id!) { try elvis.relate(parent, id!) }
        job.subIDs[key] = id!
        return id!
    }
    private var subWarned: Bool {
        get { return FREngine.subWarnedFlag.value }
        set { FREngine.subWarnedFlag.value = newValue }
    }
    private static let subWarnedFlag = FRLocked<Bool>(false)

    /// alpha.157 (user: "lower priority"): with "Wait for Elvis" on, the next file goes only when Elvis has made
    /// this one's preview - the job never has more than one file in Elvis's preview line, so other people's
    /// uploads get their previews in between. At most 10 minutes per file; an Elvis that doesn't say -> the pace only.
    private func waitForPreview(_ job: FRJob, _ elvis: FRElvisAPI, _ id: String, _ clock: FRPaceClock) throws {
        let until = Date().addingTimeInterval(600)
        var asked = 0
        while Date() < until {
            try checkCancel(job)
            var ready: Bool?
            do { ready = try elvis.previewReady(id) } catch { ready = nil }
            if ready == nil {
                if !previewUnknownLogged { previewUnknownLogged = true; services.log("W-FROUTER-9 Elvis doesn't say when a preview is made: pace only", warn: true) }
                return
            }
            if ready == true { return }
            asked += 1
            if asked == 1 || asked % 5 == 0 { say(job, "Waiting for Elvis to make the preview (others' uploads go first)" + clock.left(done: clock.started)) }
            for _ in 0..<15 { try checkCancel(job); usleep(200_000) }      // ask every 3 s
        }
        services.log("W-FROUTER-6 a preview took more than 10 minutes: going on", warn: true)
    }
    private var previewUnknownLogged: Bool {
        get { return FREngine.unknownLogged.value }
        set { FREngine.unknownLogged.value = newValue }
    }
    private static let unknownLogged = FRLocked<Bool>(false)

    /// alpha.157: a paced route's pause before every file but the first, counted down on screen; Cancel stops it.
    private func paceBefore(_ job: FRJob, _ clock: FRPaceClock) throws {
        guard clock.pace > 0, clock.started > 0 else { return }
        let end = Date().addingTimeInterval(clock.pace)
        var lastShown = -1
        while true {
            try checkCancel(job)
            let left = end.timeIntervalSinceNow
            if left <= 0 { break }
            let s = Int(left.rounded(.up))
            if s != lastShown {
                lastShown = s
                job.current = ["name": "", "index": clock.started, "count": clock.total, "sent": 0, "size": 0]
                say(job, "Paced route: next file in \(s) s" + clock.left(done: clock.started))
            }
            usleep(200_000)
        }
    }

    /// One copy through PhotoLab, with its progress shown; Retry / Skip / Stop when it fails.
    /// Returns the copied sources ([source: where it went]) or nil when skipped.
    private func copyThrough(_ job: FRJob, _ sources: [String], into: String, conflict: String, label: String,
                             count: Int, bytes: Int64) throws -> [String: String]? {
        let base = job.bytesDone
        while true {
            try checkCancel(job)
            let sent = FRLocked<Int64>(0)
            var r: J = [:]
            let done = DispatchSemaphore(value: 0)
            let t = Thread { [services] in
                r = services.copy(sources, into: into, conflict: conflict, progress: { sent.value = $0 }, cancelled: { job.cancelled })
                done.signal()
            }
            t.start()
            var last = Date.distantPast
            while done.wait(timeout: .now() + 0.4) == .timedOut {
                job.bytesDone = base + min(bytes, sent.value)
                if var c = job.current { c["sent"] = min(bytes, sent.value); job.current = c }
                if Date().timeIntervalSince(last) > 0.4 { last = Date(); emit(job) }
            }
            if FR.truthy(r["cancelled"]) || job.cancelled { job.cancelled = true; throw FRStop() }
            if let err = r["error"] as? String {
                job.bytesDone = base
                let c = try ask(job, "upload_failed", "Couldn't copy \(label)", err,
                                [["id": "retry", "label": "Retry", "primary": true], ["id": "skip", "label": "Skip"], ["id": "cancel", "label": "Stop here"]])
                job.stage = "uploading"
                if c == "skip" { return nil }
                continue
            }
            var out: [String: String] = [:]
            for d in r["done"] as? [J] ?? [] { out[FR.str(d["from"])] = FR.str(d["to"]) }
            let failed = r["failed"] as? [J] ?? []
            if !failed.isEmpty {
                job.bytesDone = base
                let why = failed.prefix(3).map { FR.str($0["why"]) }.joined(separator: "\n")
                let c = try ask(job, "upload_failed", "Couldn't copy \(failed.count == 1 && count == 1 ? label : "\(failed.count) item(s)")",
                                why + (failed.count > 3 ? "\n…and \(failed.count - 3) more" : ""),
                                [["id": "retry", "label": "Retry", "primary": true], ["id": "skip", "label": "Skip"], ["id": "cancel", "label": "Stop here"]],
                                failed.map { ["name": FR.base(FR.str($0["path"])), "detail": FR.str($0["why"])] })
                job.stage = "uploading"
                if c == "skip" { job.bytesDone = base + bytes; return out.isEmpty ? nil : out }
                // retry only what failed
                return try copyThrough(job, failed.map { FR.str($0["path"]) }, into: into, conflict: conflict, label: label,
                                       count: failed.count, bytes: bytes).map { out.merging($0) { a, _ in a } } ?? (out.isEmpty ? nil : out)
            }
            job.bytesDone = base + bytes
            return out
        }
    }

    private func copyAll(_ job: FRJob, policy: String, dest: String) throws {
        job.stage = "uploading"
        let total = job.groups.reduce(0) { $0 + ($1.planned ?? 0) }
        let clock = FRPaceClock(pace: FRPace.of(job.zone), total: total)
        var n = 0
        for (u, g) in zip(job.units, job.groups) {
            g.uploaded = 0; g.skipped = 0; g.failed = 0
            if u.skip { g.skipped = u.files.count; continue }
            let bytes = u.files.reduce(Int64(0)) { $0 + $1.size }
            if clock.pace > 0 {
                // alpha.157: a paced route copies file by file with its pause between (a folder: its folders first)
                if u.kind == "folder" {
                    try services.makeFolders(u.dirs.map { $0.isEmpty ? u.dest : FR.join(u.dest, $0) })
                }
                for f in u.files {
                    try paceBefore(job, clock)
                    n += 1
                    job.current = ["name": f.name, "index": n, "count": total, "sent": 0, "size": f.size]
                    say(job, "Copying \(n) of \(total): \(f.name)" + clock.left(done: n - 1))
                    clock.fileStarted()
                    let into = u.kind == "folder" ? (f.rel.isEmpty ? u.dest : FR.join(u.dest, f.rel)) : FR.dir(u.dest)
                    let conflict = policy == "replace" ? "replace" : "keepBoth"
                    let got = try copyThrough(job, [f.path], into: into, conflict: conflict, label: f.name, count: 1, bytes: f.size)
                    clock.fileEnded(counted: got != nil)
                    if let to = got?[f.path] {
                        g.uploaded! += 1
                        if u.kind == "file" { u.dest = to; g.folder = to; g.renamed = FR.base(to) != u.name }
                    } else {
                        g.failed! += 1
                    }
                }
                emit(job)
                continue
            }
            if u.kind == "folder" && policy == "replace" && FREngine.isDir(u.dest) {
                // Replace on a folder: copy into the existing one, replacing files with the same names.
                try services.makeFolders(u.dirs.map { $0.isEmpty ? u.dest : FR.join(u.dest, $0) })
                for rel in u.dirs {
                    let fs = u.files.filter { $0.rel == rel }
                    if fs.isEmpty { continue }
                    n += fs.count
                    job.current = ["name": rel.isEmpty ? u.name : FR.base(rel), "index": n, "count": total, "sent": 0, "size": fs.reduce(Int64(0)) { $0 + $1.size }]
                    say(job, "Copying \(n) of \(total): \(u.name)\(rel.isEmpty ? "" : "/" + rel)")
                    let got = try copyThrough(job, fs.map { $0.path }, into: rel.isEmpty ? u.dest : FR.join(u.dest, rel), conflict: "replace",
                                              label: u.name, count: fs.count, bytes: fs.reduce(Int64(0)) { $0 + $1.size })
                    let ok = got?.count ?? 0
                    g.uploaded! += ok
                    g.failed! += fs.count - ok
                }
            } else {
                n += u.files.count
                job.current = ["name": u.name, "index": n, "count": total, "sent": 0, "size": bytes]
                say(job, "Copying \(n) of \(total): \(u.name)")
                let conflict = policy == "replace" ? "replace" : "keepBoth"
                if let got = try copyThrough(job, [u.src], into: FR.dir(u.dest), conflict: conflict, label: u.name, count: 1, bytes: bytes),
                    let to = got[u.src] {
                    u.dest = to
                    g.folder = to
                    g.renamed = FR.base(to) != u.name
                    g.uploaded! += u.files.count
                } else {
                    g.failed! += u.files.count
                }
            }
            emit(job)
        }
        job.current = nil
    }

    private func finishShortcut(_ job: FRJob, _ dest: String) {
        let up = job.groups.reduce(0) { $0 + ($1.uploaded ?? 0) }
        let skipped = job.groups.reduce(0) { $0 + ($1.skipped ?? 0) }
        let failed = job.groups.reduce(0) { $0 + ($1.failed ?? 0) }
        var lines: [String] = []
        for (u, g) in zip(job.units, job.groups) {
            if u.skip { lines.append("Skipped \(u.name) (already in the folder)"); continue }
            lines.append("\(g.uploaded ?? 0) file(s) copied to \(u.dest)\(g.renamed == true ? " (renamed: same name was there)" : "")\((g.failed ?? 0) > 0 ? ", \(g.failed!) failed" : "")")
        }
        services.foldersChanged([dest])
        let opened = openNext(job, &lines, up: up, skipped: skipped, failed: failed)
        job.summary = ["title": "Done", "text": lines.joined(separator: "\n"), "uploaded": up, "skipped": skipped, "failed": failed,
                       "opened": opened.isEmpty ? NSNull() : opened.joined(separator: ", ") as Any]
        record(job, "done")
        job.stage = "done"
        services.log("FROUTER-2 shortcut drop done: \(up) copied, \(skipped) skipped, \(failed) failed", warn: failed > 0)
        say(job, "Done: \(up) copied\(failed > 0 ? ", \(failed) failed" : "")")
    }

    // MARK: 1. Which files

    private static func entry(_ path: String, rel: String, unit: Int?, whereIn: [String], imageExts: Set<String>) -> FRFile {
        let name = FR.base(path)
        let ext = name.contains(".") ? FR.ext(name) : ""
        return FRFile(path: path, name: name, ext: ext, size: fileInfo(path)?.size ?? 0, rel: rel, unit: unit, whereIn: whereIn,
                      image: imageExts.contains(ext), video: FRConfig.videoExtensions.contains(ext))
    }

    private func foldersMode(_ job: FRJob) -> Bool { return FRConfig.uploadKind(job.zone) == "folders" }

    private func scan(_ job: FRJob) throws {
        say(job, "Looking at the dropped \(foldersMode(job) ? "folders" : "files")")
        if foldersMode(job) { return try scanFolders(job) }
        let exts = Set(FRConfig.zoneExtensions(settings, job.zone))
        let imageExts = Set(FRConfig.baseExtensions + FRConfig.extendedExtensions)
        var seen = Set<String>()
        for raw in job.paths {
            let p = FR.normpath(raw)
            var items: [(String, String, [String])] = []
            if FREngine.isDir(p) {
                for (rel, _, fs) in FREngine.walk(p, hidden: false) {
                    let whereIn = [FR.base(p)] + (rel.isEmpty ? [] : rel.split(separator: "/").map(String.init))
                    for f in fs { items.append((FR.join(rel.isEmpty ? p : FR.join(p, rel), f), rel, whereIn)) }
                }
            } else {
                items.append((p, "", []))
            }
            for (f, rel, whereIn) in items {
                let name = FR.base(f)
                if name.hasPrefix(".") || seen.contains(f) { continue }
                seen.insert(f)
                let ext = name.contains(".") ? FR.ext(name) : ""
                if exts.contains(ext), FREngine.fileInfo(f)?.isFile == true {
                    job.files.append(FREngine.entry(f, rel: rel, unit: nil, whereIn: whereIn, imageExts: imageExts))
                } else {
                    job.ignored.append(name)
                }
            }
        }
        job.images = job.files.filter { $0.image }
        var names: [String: [String]] = [:]
        var order: [String] = []
        for f in job.files {
            let k = f.name.lowercased()
            if names[k] == nil { order.append(k) }
            names[k, default: []].append(f.path)
        }
        let twins = order.filter { names[$0]!.count > 1 }
        if !twins.isEmpty {
            try ask(job, "same_names", "Two dropped files have the same name",
                    "Elvis keeps a whole year in one folder, so file names must be unique. Rename these in Photo Mechanic and drop again.",
                    closeChoice(), twins.map { ["name": $0, "detail": names[$0]!.joined(separator: " · ")] })
        }
        if job.files.isEmpty {
            try ask(job, "no_files", "Nothing to upload",
                    "None of the dropped items is a type “\(FR.str(job.zone["name"]))” takes (\(FRConfig.zoneExtensions(settings, job.zone).map { $0.uppercased() }.joined(separator: ", "))). More types can be switched on in Settings.",
                    closeChoice(), job.ignored.map { ["name": $0] })
        }
        job.bytesTotal = job.files.reduce(0) { $0 + $1.size }
        let nvid = job.files.filter { $0.video }.count
        say(job, "\(job.files.count) file(s)\(nvid > 0 ? " (\(nvid) video)" : ""), \(FR.humanSize(job.bytesTotal))\(job.ignored.isEmpty ? "" : "; \(job.ignored.count) ignored")")
    }

    private func scanFolders(_ job: FRJob) throws {
        let imageExts = Set(FRConfig.baseExtensions + FRConfig.extendedExtensions)
        for raw in job.paths {
            let p = FR.normpath(raw)
            let name = FR.base(p)
            if name.hasPrefix(".") { job.ignored.append(name); continue }
            let idx = job.units.count
            let unit: FRUnit
            if FREngine.isDir(p) {
                unit = FRUnit(kind: "folder", src: p, name: name, dirs: [""])
                for (rel, _, fs) in FREngine.walk(p, hidden: false) {
                    if !rel.isEmpty { unit.dirs.append(rel) }
                    let whereIn = [name] + (rel.isEmpty ? [] : rel.split(separator: "/").map(String.init))
                    for f in fs where !f.hasPrefix(".") {
                        let fp = FR.join(rel.isEmpty ? p : FR.join(p, rel), f)
                        if FREngine.fileInfo(fp)?.isFile == true {
                            unit.files.append(FREngine.entry(fp, rel: rel, unit: idx, whereIn: whereIn, imageExts: imageExts))
                        } else {
                            job.ignored.append(f)
                        }
                    }
                }
            } else if FREngine.fileInfo(p)?.isFile == true {
                unit = FRUnit(kind: "file", src: p, name: name, dirs: [])
                unit.files = [FREngine.entry(p, rel: "", unit: idx, whereIn: [], imageExts: imageExts)]
            } else {
                job.ignored.append(name)
                continue
            }
            job.units.append(unit)
            job.files += unit.files
        }
        job.images = job.files.filter { $0.image }
        job.xmps = job.files.filter { $0.ext == "xmp" }
        var names: [String: [String]] = [:]
        var order: [String] = []
        for u in job.units {
            let k = u.name.lowercased()
            if names[k] == nil { order.append(k) }
            names[k, default: []].append(u.src)
        }
        let twins = order.filter { names[$0]!.count > 1 }
        if !twins.isEmpty {
            try ask(job, "same_names", "Two dropped items have the same name", "They would land in the same place in Elvis. Rename one of them and drop again.",
                    closeChoice(), twins.map { ["name": $0, "detail": names[$0]!.joined(separator: " · ")] })
        }
        if job.units.isEmpty {
            try ask(job, "no_files", "Nothing to upload", "Nothing was dropped that can be uploaded.", closeChoice(), job.ignored.map { ["name": $0] })
        }
        job.bytesTotal = job.files.reduce(0) { $0 + $1.size }
        let nfold = job.units.reduce(0) { $0 + $1.dirs.count }
        say(job, "\(nfold) folder(s), \(job.files.count) file(s) (\(job.images.count) image(s)), \(FR.humanSize(job.bytesTotal))\(job.ignored.isEmpty ? "" : "; \(job.ignored.count) hidden item(s) left out")")
    }

    // MARK: 2. Metadata

    private func readMetadata(_ job: FRJob) throws -> [String: J] {
        var metas: [String: J] = [:]
        let paths = job.files.filter { $0.image || $0.video }.map { $0.path }
        var i = 0
        while i < paths.count {
            try checkCancel(job)
            let end = min(i + 25, paths.count)
            say(job, "Reading metadata \(end) of \(paths.count)")
            do {
                for (k, v) in try services.readMeta(Array(paths[i..<end])) { metas[k] = v }
            } catch {
                throw FRJobError("The metadata couldn't be read: \((error as? FRJobError)?.message ?? "\(error)")")
            }
            i = end
        }
        return metas
    }

    private func shown(_ job: FRJob, _ f: FRFile) -> String {
        if let u = f.unit, !job.units.isEmpty, job.units[u].kind == "folder" {
            return job.units[u].name + "/" + (f.rel.isEmpty ? "" : f.rel + "/") + f.name
        }
        return f.rel.isEmpty ? f.name : f.rel + "/" + f.name
    }

    private func checkMetadata(_ job: FRJob, _ metas: [String: J]) throws {
        let folders = foldersMode(job)
        let xmps = folders ? job.xmps : []
        if job.images.isEmpty && xmps.isEmpty { return }
        say(job, "Checking embedded metadata" + (folders ? " and looking for XMP files" : ""))
        var problems: [J] = []
        for f in xmps {
            problems.append(["name": shown(job, f), "detail": "XMP sidecar file: not allowed. Embed its metadata in the image, then delete the XMP."])
        }
        var exempt: [String: Int] = [:]
        var inSelects: [String] = []                       // alpha.163: problem files in the job's selects folder
        for f in job.images {
            let reason = FRConfig.exemptReason(job.zone, f)
            if let r = reason { exempt[r, default: 0] += 1 }
            guard let meta = metas[f.path] else {
                if reason == nil {
                    problems.append(["name": shown(job, f), "detail": "Metadata couldn't be read."])
                    if FREngine.inSelects(f.path, job.selectsName) { inSelects.append(f.path) }
                }
                continue
            }
            let req = reason != nil ? [] : (job.zone["required_fields"] as? [Any] ?? []).map { FR.str($0) }
            let (missing, fill) = FRMeta.check(meta, req)
            var parts: [String] = []
            if !missing.isEmpty { parts.append("Missing: " + missing.joined(separator: ", ")) }
            if !fill.isEmpty { parts.append("#####FILL##### left in: " + fill.joined(separator: ", ")) }
            if !parts.isEmpty {
                problems.append(["name": shown(job, f), "detail": parts.joined(separator: " · ")])
                if FREngine.inSelects(f.path, job.selectsName) { inSelects.append(f.path) }
            }
        }
        // alpha.163 (user): every metadata problem is in the selects folder (and no XMP files) - the user may confirm
        // it as intentional and the job goes through
        if !problems.isEmpty && xmps.isEmpty && inSelects.count == problems.count {
            let c = try ask(job, "metadata", "Files in \(job.selectsName) have no (or incomplete) metadata",
                            "\(inSelects.count) of \(job.images.count) file(s) in \(job.selectsName) are missing fields that \u{201C}\(FR.str(job.zone["name"]))\u{201D} requires. "
                            + "If that is intentional, confirm it and they go up as they are, with the rest of the job. Otherwise fix them in Photo Mechanic and drop again; nothing was uploaded.",
                            [["id": "intentional", "label": "Confirm as intentional", "primary": true], ["id": "cancel", "label": "Cancel"]], problems)
            if c == "intentional" {
                job.intentional = Set(inSelects)
                services.log("FROUTER-23 \(inSelects.count) file(s) without the required metadata confirmed as intentional", warn: false)
                say(job, "Confirmed as intentional: \(inSelects.count) file(s) in \(job.selectsName) without the required metadata")
                return
            }
        }
        if !exempt.isEmpty {
            say(job, "Skipped the metadata check for \(exempt.values.reduce(0, +)) image(s): " + exempt.keys.sorted().map { "\(exempt[$0]!) \($0)" }.joined(separator: "; "))
        }
        if !problems.isEmpty {
            let nmeta = problems.count - xmps.count
            var parts: [String] = []
            if !xmps.isEmpty {
                parts.append("\(xmps.count) XMP sidecar file(s) are in the dropped folder(s). Folders go up as they are, so the metadata must be embedded in the images and there can be no XMP files.")
            }
            if nmeta > 0 {
                parts.append("\(nmeta) of \(job.images.count) \(folders ? "image(s)" : "file(s)") have empty fields that “\(FR.str(job.zone["name"]))” requires, or #####FILL#####. Fix them in Photo Mechanic.")
            }
            parts.append("Then drop the \(folders ? "folders" : "files") again. Nothing was uploaded.")
            let title = !xmps.isEmpty && nmeta > 0 ? "XMP files and metadata need fixing before upload"
                : !xmps.isEmpty ? "XMP files found: remove them before upload" : "Metadata needs fixing before upload"
            try ask(job, "metadata", title, parts.joined(separator: " "), closeChoice(), problems)
        }
    }

    // MARK: 3. Destination

    typealias Plan = (folder: String, name: String, catFolder: String?, year: String, byFile: Bool)

    /// Where one file goes under a folder tree (the job naming convention), or the reasons it can't.
    static func plan(_ meta: J, root: String, categories: [J], collection: Bool = true, fileDate: String? = nil) -> (Plan?, [String]) {
        var cats: [String: J] = [:]
        for c in categories { cats[FR.str(c["cat"]).lowercased()] = c }
        var date = FRMeta.captureDate(meta)
        var byFile = false
        if date == nil, let fd = fileDate { date = fd; byFile = true }
        let cat1 = FR.strip(FR.str(FRMeta.fieldValue(meta, "Supp Cat 1")))
        let cat2 = FR.strip(FR.str(FRMeta.fieldValue(meta, "Supp Cat 2")))
        let cat3 = FR.strip(FR.str(FRMeta.fieldValue(meta, "Supp Cat 3")))
        let c = cats[cat1.lowercased()]
        let cpath = c.map { FR.str($0["path"]) } ?? ""
        let template = cpath.isEmpty ? "{year}" : cpath
        var why: [String] = []
        var need = Set<String>(c != nil ? FRConfig.tokenMatches(template).map { $0.name } : [])
        if collection { need.formUnion(["date", "Cat2"]) }
        if date == nil && !need.isDisjoint(with: ["year", "month", "day", "date"]) { why.append("no capture date") }
        if c == nil { why.append(cat1.isEmpty ? "no Supp Cat 1" : "Supp Cat 1 “\(cat1)” isn't in the category list") }
        if cat2.isEmpty && need.contains("Cat2") { why.append("no Supp Cat 2") }
        if cat3.isEmpty && need.contains("Cat3") { why.append("no Supp Cat 3 (the path uses {Cat3})") }
        guard why.isEmpty, let cc = c else { return (nil, why) }
        let d = date ?? ""
        func sub(_ a: Int, _ b: Int) -> String {
            let chars = Array(d)
            return a < chars.count ? String(chars[a..<min(b, chars.count)]) : ""
        }
        let (filled, _) = FRConfig.fillPath(template, ["year": sub(0, 4), "month": sub(4, 6), "day": sub(6, 8), "date": d,
                                                       "Cat1": FR.str(cc["cat"]), "Cat2": cat2, "Cat3": cat3])
        let folder: String, catFolder: String?
        if template.hasPrefix("/") {
            folder = FRConfig.normPath(filled); catFolder = nil
        } else {
            folder = "\(root)/\(FR.str(cc["folder"]))/\(filled)"; catFolder = "\(root)/\(FR.str(cc["folder"]))"
        }
        let name = collection ? ([d, FR.str(cc["cat"]), cat2] + (cat3.isEmpty ? [] : [cat3])).joined(separator: "_").replacingOccurrences(of: "/", with: "-") : ""
        let usesDate = collection || !need.isDisjoint(with: ["year", "month", "day", "date"])
        return ((folder, name, catFolder, sub(0, 4), byFile && usesDate), [])
    }

    /// alpha.163: whether a file is somewhere under a folder with the selects folder's name (case and spaces ignored).
    static func inSelects(_ path: String, _ name: String) -> Bool {
        let want = FR.strip(name).lowercased()
        return path.components(separatedBy: "/").dropLast().contains { FR.strip($0).lowercased() == want }
    }

    /// alpha.160 (Turnover's "Confirm Destination"): where a drop's files would go, from some of their metadata -
    /// [(Elvis folder, collection, files)], the most files first; files that can't be placed are left out.
    static func preview(zone: J, settings: J, metas: [J]) -> [(folder: String, collection: String, files: Int)] {
        if FR.str(zone["mode"]) == "preset" {
            return [(FR.str(zone["folder"]), FRConfig.uploadKind(zone) == "folders" ? "" : FR.str(zone["collection"]), metas.count)]
        }
        let mode = FR.str(zone["mode"])
        let collect = mode == "auto" || (mode == "tree" && FRConfig.uploadKind(zone) == "files" && !FR.isFalse(zone["collection"]))
        let (root, cats) = FRConfig.treeOf(settings, zone)
        var counts: [String: (String, String, Int)] = [:]
        var order: [String] = []
        for m in metas {
            guard let p = plan(m, root: root, categories: cats, collection: collect).0 else { continue }
            let k = p.folder + "|" + p.name
            if counts[k] == nil { counts[k] = (p.folder, p.name, 0); order.append(k) }
            counts[k]!.2 += 1
        }
        return order.map { counts[$0]! }.sorted { $0.2 > $1.2 }.map { (folder: $0.0, collection: $0.1, files: $0.2) }
    }

    private func fileDate(_ f: FRFile, _ zone: J) -> String? {
        let how = FR.str((zone["exceptions"] as? J)?["date_fallback"])
        guard how == "modified" || how == "created", let a = try? FileManager.default.attributesOfItem(atPath: f.path) else { return nil }
        let d = (how == "created" ? a[.creationDate] as? Date : nil) ?? (a[.modificationDate] as? Date)
        return d.map { FR.now("yyyyMMdd", $0) }
    }

    private func route(_ f: FRFile, _ metas: [String: J], _ zone: J, _ collection: Bool) -> (Plan?, [String]) {
        let (root, cats) = FRConfig.treeOf(settings, zone)
        return FREngine.plan(metas[f.path] ?? [:], root: root, categories: cats, collection: collection, fileDate: fileDate(f, zone))
    }

    private func dateOnly(_ f: FRFile, _ metas: [String: J], _ zone: J, _ collection: Bool) -> Bool {
        let fb = (zone["exceptions"] as? J)?["date_fallback"].map { FR.str($0) } ?? "through"
        if fb != "through" { return false }
        let (root, cats) = FRConfig.treeOf(settings, zone)
        let meta = metas[f.path] ?? [:]
        return FRMeta.captureDate(meta) == nil && FREngine.plan(meta, root: root, categories: cats, collection: collection, fileDate: "19700101").0 != nil
    }

    private func collects(_ zone: J) -> Bool {
        let mode = FR.str(zone["mode"])
        if mode == "auto" { return true }
        return mode == "tree" && FRConfig.uploadKind(zone) == "files" && !FR.isFalse(zone["collection"])
    }

    private func fallback(_ job: FRJob, _ metas: [String: J], _ bad: [J], root: String, title: String, what: String, routesAll: (J) -> Bool) throws {
        let kind = FRConfig.uploadKind(job.zone)
        let zones = settings["zones"] as? [J] ?? []
        let fits = zones.filter { FRConfig.autoModes.contains(FR.str($0["mode"])) && FR.str($0["id"]) != FR.str(job.zone["id"]) && FRConfig.uploadKind($0) == kind && routesAll($0) }
        let presets = zones.filter { FR.str($0["mode"]) == "preset" && FRConfig.uploadKind($0) == kind }
        var choices: [J] = fits.enumerated().map { i, z in ["id": "zone:" + FR.str(z["id"]), "label": "Send all to “\(FR.str(z["name"]))” (its categories match)", "primary": i == 0] }
        choices += presets.map { ["id": "zone:" + FR.str($0["id"]), "label": "Send all to “\(FR.str($0["name"]))”"] }
        choices.append(["id": "cancel", "label": "Cancel", "primary": presets.isEmpty && fits.isEmpty])
        var hint: [String] = []
        if let f = fits.first { hint.append("send them to “\(FR.str(f["name"]))”, whose category list takes all of them") }
        if !presets.isEmpty { hint.append("send everything to one of your preset destinations") }
        let c = try ask(job, "nonconforming", title,
                        "\(bad.count) \(what) under \(root). Fix their metadata and drop again" + (hint.isEmpty ? "" : ", or " + hint.joined(separator: ", or ")) + ".",
                        choices, bad)
        guard let z = (fits + presets).first(where: { "zone:" + FR.str($0["id"]) == c }) else { throw FRStop() }
        job.zone = z
        try checkMetadata(job, metas)
        try destinations(job, metas)
    }

    private func filesPlan(_ job: FRJob, _ metas: [String: J], _ zone: J) -> ([String: FRGroup], [String], [J]) {
        let collect = collects(zone)
        var groups: [String: FRGroup] = [:]
        var order: [String] = []
        var bad: [J] = []
        var followers: [(FRFile, [String])] = []
        for f in job.files {
            let (p, why) = route(f, metas, zone, collect)
            guard let plan = p else {
                if FRConfig.exemptReason(zone, f) != nil || job.intentional.contains(f.path) || dateOnly(f, metas, zone, collect) { followers.append((f, why)) }
                else { bad.append(["name": shown(job, f), "detail": why.joined(separator: "; ")]) }
                continue
            }
            let key = plan.folder + "|" + plan.name
            let g: FRGroup
            if let x = groups[key] { g = x } else {
                g = FRGroup(key: key, folder: plan.folder, collection: plan.name, conforming: true, files: [])
                g.categoryFolder = plan.catFolder; g.year = plan.year; g.fileDated = 0; g.followers = 0
                groups[key] = g
                order.append(key)
            }
            g.files.append(f)
            if plan.byFile { g.fileDated! += 1 }
        }
        if !followers.isEmpty {
            if groups.count == 1, let g = groups.values.first {
                g.files += followers.map { $0.0 }
                g.followers = followers.count
            } else {
                let why = groups.isEmpty ? "no other file in the drop to go with" : "the rest of the drop goes to \(groups.count) places, so it can't tell which"
                for (f, w) in followers {
                    bad.append(["name": shown(job, f), "detail": "\(w.joined(separator: "; ")) (it can go with the rest of the drop, but \(why))"])
                }
            }
        }
        return (groups, order, bad)
    }

    private func destinations(_ job: FRJob, _ metas: [String: J]) throws {
        if foldersMode(job) { return try destinationsFolders(job, metas) }
        if FR.str(job.zone["mode"]) == "preset" {
            let folder = FR.str(job.zone["folder"]), coll = FR.str(job.zone["collection"])
            job.groups = [FRGroup(key: folder + "|" + coll, folder: folder, collection: coll, conforming: false, files: job.files)]
            say(job, "Preset destination: \(folder)")
            return
        }
        let root = FRConfig.treeOf(settings, job.zone).0
        let collect = collects(job.zone)
        let (groups, _, bad) = filesPlan(job, metas, job.zone)
        if !bad.isEmpty {
            return try fallback(job, metas, bad, root: root, title: "These files don't follow the job naming convention of “\(FR.str(job.zone["name"]))”",
                                what: "file(s) can't be given a \(collect ? "job collection" : "folder") automatically",
                                routesAll: { [unowned self] z in self.filesPlan(job, metas, z).2.isEmpty })
        }
        job.groups = groups.values.sorted { ($0.collection, $0.folder) < ($1.collection, $1.folder) }
        let dated = job.groups.reduce(0) { $0 + ($1.fileDated ?? 0) }
        let followed = job.groups.reduce(0) { $0 + ($1.followers ?? 0) }
        func extra(_ g: FRGroup) -> String { return (g.fileDated ?? 0) > 0 ? " · \(g.fileDated!) dated by file date" : "" }
        if job.groups.count > 1 {
            if collect {
                try ask(job, "multiple_jobs", "The drop contains \(job.groups.count) different jobs", "Upload each job to its own collection?",
                        [["id": "each", "label": "Upload each to its own collection", "primary": true], ["id": "cancel", "label": "Cancel"]],
                        job.groups.map { ["name": $0.collection + ".collection", "detail": "\($0.files.count) file(s) · \($0.folder)\(extra($0))"] })
            } else {
                try ask(job, "multiple_jobs", "The drop goes to \(job.groups.count) different folders", "Upload each file to its own folder?",
                        [["id": "each", "label": "Upload each to its folder", "primary": true], ["id": "cancel", "label": "Cancel"]],
                        job.groups.map { ["name": $0.folder, "detail": "\($0.files.count) file(s)\(extra($0))"] })
            }
        }
        if dated > 0 {
            say(job, "\(dated) file(s) have no capture date: their file's \(FR.str((job.zone["exceptions"] as? J)?["date_fallback"])) date was used")
        }
        if followed > 0 { say(job, "\(followed) file(s) without routing metadata or capture date go with the rest of the drop") }
        say(job, "Destination: " + job.groups.map { $0.collection.isEmpty ? $0.folder : $0.collection }.joined(separator: ", "))
    }

    private func unitBase(_ u: FRUnit, _ metas: [String: J], _ zone: J, skip: Set<String> = []) -> ((String, String?, Int)?, [String]) {
        if FR.str(zone["mode"]) == "preset" { return ((FR.str(zone["folder"]), nil, 0), []) }
        let media = u.files.filter { ($0.image || $0.video) && !skip.contains($0.path) }      // alpha.163: confirmed files don't vote
        let strict = media.filter { $0.image && FRConfig.exemptReason(zone, $0) == nil && !dateOnly($0, metas, zone, false) }
        var dests: [String: (String, String?, [Bool])] = [:]
        var order: [String] = []
        var why: [String] = []
        for f in strict.isEmpty ? media : strict {
            let (p, w) = route(f, metas, zone, false)
            if let plan = p {
                let k = plan.folder + "\u{0}" + (plan.catFolder ?? "")
                if dests[k] == nil { dests[k] = (plan.folder, plan.catFolder, []); order.append(k) }
                dests[k]!.2.append(plan.byFile)
            } else if !strict.isEmpty {
                why.append("\(f.rel.isEmpty ? "" : f.rel + "/")\(f.name): \(w.joined(separator: "; "))")
            }
        }
        if !why.isEmpty { return (nil, Array(why.prefix(3)) + (why.count > 3 ? ["…and \(why.count - 3) more image(s)"] : [])) }
        if dests.isEmpty {
            return (nil, [media.isEmpty ? "no images in it to read the destination from"
                                        : "none of its images carries the metadata to route it (Supp Cats and a capture date)"])
        }
        if dests.count > 1 {
            let parts = order.map { dests[$0]! }.sorted { $0.2.count > $1.2.count }.map { "\($0.0) (\($0.2.count))" }
            return (nil, ["its images point to different places: " + parts.joined(separator: "; ")])
        }
        let d = dests[order[0]]!
        return ((d.0, d.1, d.2.filter { $0 }.count), [])
    }

    private func destinationsFolders(_ job: FRJob, _ metas: [String: J]) throws {
        let zone = job.zone
        var bases: [(String, String?, Int)] = []
        var bad: [J] = []
        for u in job.units {
            // alpha.162 (user: Turnover's archive goes to Elvis): a folder chosen in Turnover is where the dropped
            // folders go, whatever their metadata says
            if let o = job.folderOverride { bases.append((o, nil, 0)); continue }
            let (b, why) = unitBase(u, metas, zone, skip: job.intentional)
            if let b = b { bases.append(b) } else { bad.append(["name": u.name + (u.kind == "folder" ? "/" : ""), "detail": why.joined(separator: " · ")]); bases.append(("", nil, 0)) }
        }
        if !bad.isEmpty {
            let root = FRConfig.treeOf(settings, zone).0
            return try fallback(job, metas, bad, root: root, title: "These can't be routed by “\(FR.str(zone["name"]))”",
                                what: "dropped item(s) can't be given a folder automatically",
                                routesAll: { [unowned self] z in job.units.allSatisfy { self.unitBase($0, metas, z).0 != nil } })
        }
        var groups: [String: FRGroup] = [:]
        for (i, (u, b)) in zip(job.units, bases).enumerated() {
            let (base, catFolder, dated) = b
            u.base = base
            u.dest = u.kind == "folder" ? base + "/" + u.name : base
            u.fileDated = dated
            if dated > 0 { say(job, "\(u.name): no capture date, so the file's \(FR.str((zone["exceptions"] as? J)?["date_fallback"])) date chose \(base)") }
            if u.kind == "file" {
                let key = "loose|" + base
                let g = groups[key] ?? {
                    let n = FRGroup(key: key, folder: base, collection: "", conforming: false, files: [])
                    n.mirror = true; n.base = base; n.categoryFolder = catFolder; n.fileDated = 0
                    return n
                }()
                g.files += u.files
                g.fileDated! += dated
                groups[key] = g
                continue
            }
            for rel in u.dirs {
                let dest = u.dest + (rel.isEmpty ? "" : "/" + rel)
                let g = FRGroup(key: dest, folder: dest, collection: "", conforming: false, files: u.files.filter { $0.rel == rel })
                g.mirror = true; g.unit = i; g.base = base; g.categoryFolder = catFolder; g.fileDated = rel.isEmpty ? dated : 0
                groups[dest] = g
            }
        }
        job.groups = groups.values.sorted { $0.folder < $1.folder }
        say(job, "Destination: " + Set(job.units.map { $0.dest }).sorted().joined(separator: ", "))
    }

    // MARK: 4. Sign in

    private func connect(_ job: FRJob, forceReenter: Bool = false, why: String? = nil) throws {
        var reenter = forceReenter
        var reason = why
        while true {
            try checkCancel(job)
            say(job, "Signing in to Elvis")
            let user: String, pw: String
            do {
                (user, pw) = try services.credential(name: FR.str(settings["login_name"]),
                                                     purpose: reenter ? "Upload files to Elvis as you." : "Upload files to Elvis (\(FR.str(settings["server"]))) as you.",
                                                     reenter: reenter, message: reenter ? (reason ?? "Elvis didn't accept the saved login.") : nil)
            } catch {
                try ask(job, "no_login", "No Elvis login", "The router can't sign in without your Elvis login (\((error as? FRJobError)?.message ?? "\(error)")).",
                        [["id": "retry", "label": "Try again", "primary": true], ["id": "cancel", "label": "Cancel"]])
                continue
            }
            do {
                // alpha.167 (user): PhotoLab's Elvis - its login (asked by PhotoLab if needed), its session
                let e = try services.makeElvis(FR.str(settings["server"]))
                let info = try e.login(user, pw)
                elvis = e
                let who = FR.str(info["username"]).isEmpty ? user : FR.str(info["username"])
                say(job, who.isEmpty ? "Signed in to Elvis (PhotoLab's login)" : "Signed in as \(who) (PhotoLab's login)")
                return
            } catch let e as FRElvisError {
                if e.kind == "auth" {
                    // alpha.164 (user): Elvis's own reason (e.g. an expired password) is shown as it says it
                    let expired = e.message.lowercased().contains("expir")
                    let c = try ask(job, "login_failed", expired ? "Your Elvis password has expired" : "Elvis didn't accept the login",
                                    "Elvis says: \u{201C}\(e.message)\u{201D}." + (expired ? " Change your password in Elvis (in its web page), then enter the new one here." : ""),
                                    [["id": "reenter", "label": "Enter login again", "primary": true], ["id": "cancel", "label": "Cancel"]])
                    reenter = c == "reenter"
                    reason = "Elvis said: \u{201C}\(e.message)\u{201D}"
                } else {
                    try ask(job, "network", "Can't reach Elvis", e.message + " Check that this Mac is on the network, and the server address in Settings.",
                            [["id": "retry", "label": "Retry", "primary": true], ["id": "cancel", "label": "Cancel"]])
                }
            }
        }
    }

    // MARK: 5. Folders

    private func folders(_ job: FRJob) throws {
        guard let elvis = elvis else { return }
        var known: [String: String] = [:]     // "yes" / "no" / "pending"
        func exists(_ p: String) throws -> Bool {
            if known[p] == nil {
                let parent = FR.dir(p)
                if !parent.isEmpty && parent != "/", try (known[parent] == "pending" || !exists(parent)) {
                    known[p] = "no"
                } else {
                    try checkCancel(job)
                    known[p] = try elvis.folderExists(p) ? "yes" : "no"
                }
            }
            return known[p] != "no"
        }
        func chain(_ start: String) throws -> [String] {
            var out: [String] = []
            var p = start
            while !p.isEmpty && p != "/", try !exists(p) { out.insert(p, at: 0); p = FR.dir(p) }
            return out
        }
        func pending(_ p: String) -> Bool { return known[p] == "pending" }
        func categoryCheck(_ g: FRGroup) throws {
            if g.conforming || g.mirror, let cf = g.categoryFolder, try !exists(cf) {
                let where_ = FR.str(job.zone["mode"]) == "tree" ? "the folder tree of “\(FR.str(job.zone["name"]))”" : "the category list"
                try ask(job, "folder_missing", "Category folder not found in Elvis",
                        "“\(cf)” doesn't exist. Check \(where_) in Settings (folder names must match Elvis exactly).", closeChoice())
            }
        }
        func askCreate(_ folder: String, _ conforming: Bool) throws {
            let missing = try chain(folder)
            let more = missing.count - 1
            let c = try ask(job, "create_folder", "Folder doesn't exist yet",
                            "“\(folder)” isn't in Elvis yet. Create it?\(more > 0 ? " (Also \(more) folder(s) above it: \(missing.dropLast().joined(separator: ", ")).)" : "")\(conforming && FR.str(job.zone["mode"]) == "auto" ? " (A new year starts a new folder.)" : "")",
                            [["id": "create", "label": more > 0 ? "Create folders" : "Create folder", "primary": true], ["id": "cancel", "label": "Cancel"]])
            if c == "create" {
                job.mkdirs += missing
                for p in missing { known[p] = "pending" }
            }
        }
        for g in job.groups where !g.mirror {
            say(job, "Checking \(g.folder)")
            if try exists(g.folder), !pending(g.folder) { g.folderNew = false; continue }
            if !pending(g.folder) {
                try categoryCheck(g)
                try askCreate(g.folder, g.conforming)
            }
            g.folderNew = true
            g.folderPendingCreate = true
        }
        let mirror = job.groups.filter { $0.mirror }
        for base in Set(mirror.compactMap { $0.base }).sorted() {
            say(job, "Checking \(base)")
            if try !exists(base) {
                if let g = mirror.first(where: { $0.base == base }) { try categoryCheck(g) }
                try askCreate(base, false)
            }
        }
        for u in job.units where u.kind == "folder" {
            if !pending(u.base), try exists(u.dest) {
                try ask(job, "folder_exists", "“\(u.name)” is already in Elvis",
                        "“\(u.dest)” already exists. Upload into it? Its subfolders are matched by name; files with the same names are handled in the next step. Nothing in Elvis is deleted.",
                        [["id": "merge", "label": "Upload into the existing folder", "primary": true], ["id": "cancel", "label": "Cancel"]])
            }
        }
        for g in mirror {
            let p = g.folder, parent = FR.dir(p)
            if try pending(p) || pending(parent) || !exists(p) {
                if !pending(p) { job.mkdirs.append(p); known[p] = "pending" }
                g.folderNew = true
                g.folderPendingCreate = true
            } else {
                g.folderNew = false
            }
        }
        var seen = Set<String>()
        job.mkdirs = job.mkdirs.filter { seen.insert($0).inserted }
    }

    // MARK: 6+7. Collections and duplicates

    private func collectionsAndDuplicates(_ job: FRJob, recheck: Bool = false) throws {
        guard let elvis = elvis else { return }
        var policyItems: [J] = []
        job.resumeSkip = []
        for g in job.groups {
            try checkCancel(job)
            say(job, g.collection.isEmpty ? "Checking \(g.folder)" : "Looking for collection \(g.collection)")
            g.collectionID = nil
            g.members = []
            if g.folderPendingCreate {
                g.dups = [:]
            } else {
                if !g.collection.isEmpty {
                    g.collectionID = try elvis.findCollection(g.folder, g.collection)
                    if let id = g.collectionID { g.members = try elvis.collectionMembers(id) }
                }
                say(job, "Checking for duplicate file names in \(g.folder)")
                g.dups = try elvis.existingNames(g.folder, g.files.map { $0.name })
            }
            g.collectionNew = !g.collection.isEmpty && g.collectionID == nil
            // alpha.164 (user): the job's collection is already there, made by someone else - maybe uploading it right now
            if let cid = g.collectionID, !recheck, job.resumeIDs.isEmpty, let info = try? elvis.assetInfo(cid),
               let who = info["assetCreator"].map({ FR.str($0) }), !who.isEmpty,
               who.lowercased() != (elvis.signedInUser ?? "").lowercased() {
                let when = FREngine.whenText(info["assetCreated"])
                try ask(job, "collection_exists", "This job\u{2019}s collection is already in Elvis",
                        "\u{201C}\(g.collection)\u{201D} was made by \(who)\(when.isEmpty ? "" : " " + when). Someone may be uploading this job right now, or did before. "
                        + "Continue adds this drop to it (files already there are asked about next).",
                        [["id": "continue", "label": "Continue", "primary": true], ["id": "cancel", "label": "Cancel"]])
            }
            for f in g.files {
                if let aid = g.dups[f.name.lowercased()], job.resumeIDs.contains(aid) {
                    job.resumeSkip.insert(f.path)          // put there by the earlier run of this drop: no question
                    continue
                }
                if let aid = g.dups[f.name.lowercased()] {
                    policyItems.append(["name": f.name, "detail": g.members.contains(aid) ? "already in this job's collection" : "a file with this name is already in \(g.folder)"])
                }
            }
            g.planned = g.files.count
        }
        let previous = recheck ? job.dupPolicy : "none"
        job.dupPolicy = previous
        if !policyItems.isEmpty && previous == "none" {
            var choices: [J] = [["id": "skip", "label": "Skip these files", "primary": true], ["id": "copy", "label": "Upload as numbered copies"]]
            if !job.noReplace { choices.append(["id": "replace", "label": "Replace with new versions"]) }   // alpha.164: not for the archive
            choices.append(["id": "cancel", "label": "Cancel everything"])
            job.dupPolicy = try ask(job, "duplicates", "\(policyItems.count) file name(s) already exist in Elvis", "Choose what to do with these files. Other files upload normally.",
                                    choices, policyItems)
        }
        if !job.resumeSkip.isEmpty { say(job, "Continuing an earlier run of this drop: \(job.resumeSkip.count) file(s) are already in Elvis") }
        let skip = job.dupPolicy == "skip"
        func goes(_ g: FRGroup, _ f: FRFile) -> Bool { return !job.resumeSkip.contains(f.path) && !(skip && g.dups[f.name.lowercased()] != nil) }
        for g in job.groups { g.planned = g.files.filter { goes(g, $0) }.count }
        job.bytesTotal = job.groups.reduce(0) { t, g in t + g.files.filter { goes(g, $0) }.reduce(0) { $0 + $1.size } }
        say(job, "Plan ready: \(job.groups.reduce(0) { $0 + ($1.planned ?? 0) }) file(s) to upload")
    }

    // MARK: 8. Upload

    private func upload(_ job: FRJob) throws {
        guard let elvis = elvis else { return }
        job.stage = "uploading"
        let totalFiles = job.groups.reduce(0) { $0 + ($1.planned ?? 0) }
        var n = 0
        let retries = FR.int(settings["retries"]) ?? 3
        for p in job.mkdirs {
            try checkCancel(job)
            say(job, "Creating folder \(p)")
            do { try elvis.createFolder(p) } catch let e as FRElvisError { if !e.message.lowercased().contains("exist") { throw e } }
        }
        job.mkdirs = []
        for g in job.groups { g.folderPendingCreate = false }
        let clock = FRPaceClock(pace: FRPace.of(job.zone), total: totalFiles)
        try waitWhileStillWritten(job)
        writeRunRecord(job, done: 0, total: totalFiles, force: true)
        var lastFolderCheck = Date()
        // alpha.167 (user): Replace only after PhotoLab's one confirmation of every file it would replace
        var replaceOK: Set<String>? = nil
        if job.dupPolicy == "replace" && !job.noReplace {
            var items: [(path: String, id: String, folder: String)] = []
            for g in job.groups {
                for f in g.files where !job.resumeSkip.contains(f.path) {
                    if let ex = g.dups[f.name.lowercased()] { items.append((path: f.path, id: ex, folder: g.folder)) }
                }
            }
            if !items.isEmpty {
                say(job, "PhotoLab asks before replacing \(items.count) file(s) in Elvis")
                replaceOK = try elvis.confirmReplace(items)
                if let ok = replaceOK, ok.count < items.count { say(job, "\(items.count - ok.count) file(s) will not be replaced (PhotoLab said no or the user declined): skipped") }
            }
        }
        for g in job.groups {
            g.uploaded = 0; g.skipped = 0; g.copies = 0; g.replaced = 0; g.failed = 0
            g.ids = []
            if !g.collection.isEmpty && g.collectionID == nil {
                say(job, "Creating collection \(g.collection)")
                g.collectionID = try elvis.createCollection(g.folder, g.collection)
            }
            for f in g.files {
                try checkCancel(job)
                let existing = g.dups[f.name.lowercased()]
                if job.resumeSkip.contains(f.path) {
                    g.skipped! += 1
                    if let id = existing { g.ids.append(id) }
                    continue
                }
                if existing != nil && job.dupPolicy == "skip" { g.skipped! += 1; continue }
                if let ex = existing, job.dupPolicy == "replace", !job.noReplace, let ok = replaceOK, !ok.contains(ex) { g.skipped! += 1; continue }
                // alpha.164: the destination folder still where it was (once a minute: one small request)
                if Date().timeIntervalSince(lastFolderCheck) >= FREngine.folderCheckEvery {
                    lastFolderCheck = Date()
                    try checkFolderStillThere(job, elvis, g, sent: n, total: totalFiles)
                }
                // alpha.164: the file as it was checked (not moved, deleted or changed since)
                guard try sourceStillGood(job, f) else { g.failed! += 1; continue }
                try paceBefore(job, clock)
                n += 1
                job.current = ["name": f.name, "index": n, "count": totalFiles, "sent": 0, "size": f.size]
                say(job, "Uploading \(n) of \(totalFiles): \(f.name)" + clock.left(done: n - 1))
                clock.fileStarted()
                let base = job.bytesDone
                let sent = FRLocked<Int64>(0)
                var last = Date()
                let tick = { [unowned self] in
                    job.bytesDone = base + sent.value
                    if var c = job.current { c["sent"] = sent.value; job.current = c }
                    if Date().timeIntervalSince(last) > 0.4 { last = Date(); self.emit(job) }
                }
                var attempt = 0
                var rename = existing != nil
                var hit: String?
                // 1. the upload (only this is ever tried again: a file Elvis took is never sent twice)
                while hit == nil {
                    do {
                        if let ex = existing, job.dupPolicy == "replace", !job.noReplace {
                            hit = try elvis.upload(f.path, folder: g.folder, autoRename: false, replaceID: ex, progress: { s, _ in sent.value = s },
                                                   cancelled: { job.cancelled }, tick: tick)
                            g.replaced! += 1
                        } else {
                            hit = try elvis.upload(f.path, folder: g.folder, autoRename: rename, replaceID: nil, progress: { s, _ in sent.value = s },
                                                   cancelled: { job.cancelled }, tick: tick)
                            if rename { g.copies! += 1 }
                        }
                    } catch let e as FRElvisError {
                        if e.kind == "cancelled" { throw FRStop() }
                        attempt += 1
                        services.log("W-FROUTER-3 an upload failed (attempt \(attempt), \(e.kind ?? "error")\(e.code.map { " \($0)" } ?? ""))", warn: true)
                        job.bytesDone = base
                        switch try uploadProblem(job, elvis, g, f, e, attempt: attempt, retries: retries, sent: n, total: totalFiles) {
                        case .retry: continue
                        case .copy: rename = true; continue
                        case .skip: g.failed! += 1; clock.fileEnded(counted: false)
                        case .skipTaken: g.skipped! += 1; clock.fileEnded(counted: false)
                        }
                        break
                    }
                }
                guard let id = hit else { emit(job); continue }
                g.ids.append(id)
                // 2. into the job's collection (a collection deleted meanwhile is asked about, once)
                try relateUploaded(job, elvis, g, f, id)
                if FR.truthy(job.zone["pace_wait"]) && n < totalFiles { try waitForPreview(job, elvis, id, clock) }
                clock.fileEnded()
                g.uploaded! += 1
                job.bytesDone = base + f.size
                writeRunRecord(job, done: n, total: totalFiles)
                emit(job)
            }
        }
        job.current = nil
        writeRunRecord(job, done: n, total: totalFiles, force: true)
        try countAtTheEnd(job, elvis)
    }

    // MARK: alpha.164 (user): safeties during the upload

    static var folderCheckEvery: TimeInterval = 60
    static var stillWrittenAge: TimeInterval = 120
    enum Next { case retry, copy, skip, skipTaken }

    /// What to do after a failed upload: wait and retry (network, server), sign in again (expired session or
    /// password - Elvis's own words shown), stop (no permission), pause (Elvis full or down), ask (taken meanwhile).
    private func uploadProblem(_ job: FRJob, _ elvis: FRElvisAPI, _ g: FRGroup, _ f: FRFile, _ e: FRElvisError,
                               attempt: Int, retries: Int, sent: Int, total: Int) throws -> Next {
        let low = e.message.lowercased()
        // someone else (another station) uploaded this name since the check
        if e.kind == "exists" || low.contains("already exists") {
            if let p = job.takenPolicy { return p == "copy" ? .copy : .skipTaken }
            let c = try ask(job, "taken", "\(f.name) was just put into Elvis by someone else",
                            "When the job was checked, \(g.folder) had no \(f.name); now it has. Someone else (another station) is probably uploading the same files. "
                            + "Skip it (the one in Elvis stays), upload yours as a numbered copy, or stop. Your answer is used for any more of these in this job.",
                            [["id": "skip", "label": "Skip", "primary": true], ["id": "copy", "label": "Upload as numbered copy"], ["id": "cancel", "label": "Stop here"]])
            job.stage = "uploading"
            job.takenPolicy = c
            services.log("W-FROUTER-11 a file name appeared in Elvis during the upload (someone else uploading)", warn: true)
            return c == "copy" ? .copy : .skipTaken
        }
        // Elvis full, or down for maintenance: wait for the user, without counting tries
        if e.code == 503 || e.code == 507 || low.contains("maintenance") || low.contains("disk") || low.contains("no space") || low.contains("quota") {
            services.log("W-FROUTER-12 Elvis isn't accepting files (\(e.code.map { String($0) } ?? "no code"))", warn: true)
            try ask(job, "elvis_busy", "Elvis isn\u{2019}t accepting files right now",
                    "Elvis says: \u{201C}\(e.message)\u{201D}. It may be full or under maintenance. \(sent - 1) of \(total) file(s) are in Elvis. Retry when it\u{2019}s back, or stop (run the drop again later to continue).",
                    [["id": "retry", "label": "Retry", "primary": true], ["id": "cancel", "label": "Stop here"]])
            job.stage = "uploading"
            freshSession()
            return .retry
        }
        if e.kind == "auth" {
            // the session ran out, the password expired, or no permission for this folder
            var reloginError: FRElvisError?
            do { try elvis.relogin() } catch let r as FRElvisError { reloginError = r } catch { reloginError = FRElvisError("\(error)", nil, "auth") }
            if let r = reloginError, r.kind == "auth" {
                let expired = r.message.lowercased().contains("expir") || r.message.lowercased().contains("password")
                services.log("W-FROUTER-13 Elvis no longer accepts the saved login\(expired ? " (password expired?)" : "")", warn: true)
                let c = try ask(job, "login_expired", expired ? "Your Elvis password has expired" : "Elvis no longer accepts your login",
                                "Elvis says: \u{201C}\(r.message)\u{201D}. " + (expired ? "Change your password in Elvis (in its web page), then enter the new one here. " : "Enter your login again. ")
                                + "\(sent - 1) of \(total) file(s) are in Elvis; the upload goes on from here.",
                                [["id": "login", "label": "Enter login", "primary": true], ["id": "cancel", "label": "Stop here"]])
                job.stage = "uploading"
                if c == "login" { try connect(job, forceReenter: true, why: "Elvis said: \u{201C}\(r.message)\u{201D}") }
                return .retry
            }
            if reloginError == nil && (e.code == 403 || low.contains("permission") || low.contains("not allowed") || low.contains("denied")) && attempt >= 2 {
                services.log("E-FROUTER-3 Elvis refuses files in the destination folder (no permission)", warn: true)
                try ask(job, "denied", "Elvis won\u{2019}t take files in \(g.folder)",
                        "Elvis says: \u{201C}\(e.message)\u{201D}. Your login can\u{2019}t add files there (no permission). Nothing more is sent: \(sent - 1) of \(total) file(s) are in Elvis.",
                        closeChoice())
            }
            if attempt <= 2 { return .retry }
        }
        if (e.kind == "network" || e.kind == "server") && attempt <= retries {
            let wait = [2, 5, 10, 20, 30][min(attempt - 1, 4)]
            say(job, "Problem with \(f.name) (\(e.message)). Retrying in \(wait) s\u{2026}")
            for _ in 0..<(wait * 5) { try checkCancel(job); usleep(200_000) }
            freshSession()
            return .retry
        }
        let c = try ask(job, "upload_failed", "Couldn't upload \(f.name)", e.message,
                        [["id": "retry", "label": "Retry", "primary": true], ["id": "skip", "label": "Skip this file"], ["id": "cancel", "label": "Stop here"]])
        job.stage = "uploading"
        if c == "retry" { freshSession(); return .retry }
        return .skip
    }

    /// The uploaded file into the job's collection (or its sub-collection). A collection deleted in Elvis meanwhile:
    /// made again (with what this run already put in it), the job going on without it, or a stop - asked once.
    private func relateUploaded(_ job: FRJob, _ elvis: FRElvisAPI, _ g: FRGroup, _ f: FRFile, _ id: String) throws {
        guard let cid = g.collectionID else {
            if !job.subCollections.isEmpty && !subWarned {
                subWarned = true
                services.log("W-FROUTER-7 sub-collections asked for, but this zone makes no collection: files uploaded without", warn: true)
            }
            return
        }
        let sub = job.subCollections.first(where: { f.path.hasPrefix($0.path + "/") })
        var tries = 0
        while true {
            tries += 1
            do {
                if let s = sub { try elvis.relate(try subCollection(job, elvis, g, s.name, parent: g.collectionID ?? cid), id) }
                else { try elvis.relate(g.collectionID ?? cid, id) }
                return
            } catch let e as FRElvisError where e.kind == "notfound" && tries <= 2 {
                if sub != nil && tries == 1 {
                    // the sub-collection went: find or make it again
                    job.subIDs = job.subIDs.filter { !$0.key.hasPrefix(g.folder + "/" + g.collection + ".collection|") }
                    continue
                }
                services.log("W-FROUTER-14 the job's collection was deleted in Elvis during the upload", warn: true)
                let c = try ask(job, "collection_gone", "The collection \(g.collection) isn\u{2019}t in Elvis any more",
                                "It was deleted (or emptied away) in Elvis while this job was uploading. Make it again - with the \(g.ids.count) file(s) this run already uploaded - and go on, go on without a collection, or stop.",
                                [["id": "recreate", "label": "Make it again and go on", "primary": true], ["id": "without", "label": "Go on without it"], ["id": "cancel", "label": "Stop here"]])
                job.stage = "uploading"
                if c == "without" { g.collectionID = nil; return }
                let nid = try elvis.createCollection(g.folder, g.collection)
                g.collectionID = nid
                g.collectionNew = true
                job.subIDs = [:]
                for old in g.ids where old != id { try? elvis.relate(nid, old) }
            }
        }
    }

    /// The destination folder moved, renamed or deleted in Elvis: sending more would quietly make a new folder at
    /// the old place and split the job. Asked: make it again there, or stop.
    private func checkFolderStillThere(_ job: FRJob, _ elvis: FRElvisAPI, _ g: FRGroup, sent: Int, total: Int) throws {
        guard let there = try? elvis.folderExists(g.folder), !there else { return }
        services.log("W-FROUTER-15 the destination folder was moved or deleted in Elvis during the upload", warn: true)
        let c = try ask(job, "folder_gone", "The Elvis folder isn\u{2019}t where it was",
                        "\u{201C}\(g.folder)\u{201D} was moved, renamed or deleted in Elvis while this job was uploading (\(sent) of \(total) sent; those stay where they are now). "
                        + "Sending more would make a new folder at the old place, splitting the job.",
                        [["id": "cancel", "label": "Stop here", "primary": true], ["id": "recreate", "label": "Make it again there and go on"]])
        job.stage = "uploading"
        if c == "recreate" {
            do { try elvis.createFolder(g.folder) } catch let e as FRElvisError { if !e.message.lowercased().contains("exist") { throw e } }
        }
    }

    /// The file still as it was checked: gone (moved, deleted, share disconnected) -> Retry / Skip / Stop;
    /// changed size -> upload it as it is now / skip / stop. false = skip it.
    private func sourceStillGood(_ job: FRJob, _ f: FRFile) throws -> Bool {
        while true {
            let attrs = try? FileManager.default.attributesOfItem(atPath: f.path)
            guard let a = attrs else {
                services.log("W-FROUTER-16 a file of the job can't be read any more (moved, deleted or the share disconnected)", warn: true)
                let c = try ask(job, "source_missing", "\(f.name) can\u{2019}t be read any more",
                                "It was moved or deleted, or the share it\u{2019}s on was disconnected, after the job was checked. Reconnect it and click Retry, skip this file, or stop.",
                                [["id": "retry", "label": "Retry", "primary": true], ["id": "skip", "label": "Skip this file"], ["id": "cancel", "label": "Stop here"]])
                job.stage = "uploading"
                if c == "skip" { return false }
                continue
            }
            let size = (a[.size] as? NSNumber)?.int64Value ?? f.size
            if size == f.size { return true }
            services.log("W-FROUTER-17 a file of the job changed after it was checked", warn: true)
            let c = try ask(job, "source_changed", "\(f.name) changed after the job was checked",
                            "Its size went from \(FRElvis.mb(f.size)) to \(FRElvis.mb(size)) - someone may be saving or copying it right now. Upload it as it is now, skip it, or stop.",
                            [["id": "upload", "label": "Upload it as it is now", "primary": true], ["id": "skip", "label": "Skip this file"], ["id": "cancel", "label": "Stop here"]])
            job.stage = "uploading"
            return c == "upload"
        }
    }

    /// Files still being copied into the job: any changed in the last 2 minutes is looked at twice, 3 s apart.
    private func waitWhileStillWritten(_ job: FRJob) throws {
        let fm = FileManager.default
        func sizes(_ files: [FRFile]) -> [String: Int64] {
            var o: [String: Int64] = [:]
            for f in files { o[f.path] = ((try? fm.attributesOfItem(atPath: f.path))?[.size] as? NSNumber)?.int64Value ?? -1 }
            return o
        }
        let recent = job.groups.flatMap { $0.files }.filter { f in
            guard let d = (try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date else { return false }
            return Date().timeIntervalSince(d) < FREngine.stillWrittenAge
        }
        if recent.isEmpty { return }
        while true {
            let a = sizes(recent)
            for _ in 0..<15 { try checkCancel(job); usleep(200_000) }
            let b = sizes(recent)
            let moving = recent.filter { a[$0.path] != b[$0.path] }
            if moving.isEmpty { return }
            let c = try ask(job, "still_copying", "\(moving.count) file(s) are still being written",
                            "Their size is still changing - a copy into the job may still be running. Wait for it (checked again), upload as they are, or cancel.",
                            [["id": "wait", "label": "Wait and check again", "primary": true], ["id": "upload", "label": "Upload as they are"], ["id": "cancel", "label": "Cancel"]],
                            moving.prefix(50).map { ["name": $0.name] as J })
            job.stage = "uploading"
            if c == "upload" { return }
        }
    }

    /// The light end-of-job check: how many of the ids this run put in Elvis Elvis has (100 a request, wherever
    /// they were moved to). Missing ones count as failed, so the job doesn't count as complete.
    private func countAtTheEnd(_ job: FRJob, _ elvis: FRElvisAPI) throws {
        let ids = Array(Set(job.groups.flatMap { $0.ids }))
        if ids.isEmpty { return }
        say(job, "Checking that Elvis has the \(ids.count) file(s)")
        guard let found = (try? elvis.countIDs(ids)) ?? nil else { return }
        if found >= ids.count { return }
        let missing = ids.count - found
        services.log("W-FROUTER-10 \(missing) uploaded file(s) are not in Elvis at the end of the job", warn: true)
        if let g = job.groups.first(where: { !$0.ids.isEmpty }) { g.failed = (g.failed ?? 0) + missing }
        say(job, "\(missing) of the uploaded file(s) aren\u{2019}t in Elvis any more (deleted meanwhile?)")
    }

    // MARK: The run record (alpha.164): a drop that stopped can go on where it was

    static var runRecordPath: String { return FR.join(FRConfig.dataDir, "running.json") }

    private var recordWritten = Date.distantPast

    /// Kept while a drop uploads (every 10 files or 15 s): the drop, how far it got, the ids it put in Elvis.
    private func writeRunRecord(_ job: FRJob, done: Int, total: Int, force: Bool = false) {
        if job.dryRun { return }
        if !force && done % 10 != 0 && Date().timeIntervalSince(recordWritten) < 15 { return }
        recordWritten = Date()
        let ids = Array(Set(job.groups.flatMap { $0.ids }).union(job.resumeIDs))
        let rec: J = ["zone": FR.str(job.zone["id"]), "zone_name": FR.str(job.zone["name"]), "paths": job.paths, "options": job.options,
                      "done": done + job.resumeSkip.count, "total": total + job.resumeSkip.count, "ids": ids, "when": FR.now("yyyy-MM-dd HH:mm")]
        _ = services.writeShared(FREngine.runRecordPath, FR.json(rec))
    }

    func clearRunRecord() { _ = services.writeShared(FREngine.runRecordPath, "{}") }

    /// The record of a drop that didn't finish, if there is one.
    static func runRecord() -> J? {
        guard let d = FRConfig.read(runRecordPath), let o = (try? JSONSerialization.jsonObject(with: d)) as? J, !FR.str(o["zone"]).isEmpty else { return nil }
        return o
    }

    static func whenText(_ v: Any?) -> String {
        var date: Date?
        if let n = v as? NSNumber { date = Date(timeIntervalSince1970: n.doubleValue > 1e11 ? n.doubleValue / 1000 : n.doubleValue) }
        else if let t = v as? String {
            let f = ISO8601DateFormatter()
            date = f.date(from: t) ?? Double(t).map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) }
        }
        guard let d = date else { return "" }
        let fmt = DateFormatter()
        fmt.dateFormat = Calendar.current.isDateInToday(d) ? "'today at' h:mm a" : "'on' MMM d 'at' h:mm a"
        return fmt.string(from: d)
    }

    private func freshSession() {
        do { try elvis?.relogin() } catch { services.log("W-FROUTER-4 signing in again before a retry failed", warn: true) }
    }

    // MARK: 9. Finish

    private func mirrorDests(_ job: FRJob) -> [(String, [FRGroup])] {
        var out: [String: [FRGroup]] = [:]
        for g in job.groups where g.mirror {
            let key = g.unit.map { job.units[$0].dest } ?? g.folder
            out[key, default: []].append(g)
        }
        return out.keys.sorted().map { ($0, out[$0]!) }
    }

    private func finish(_ job: FRJob) {
        let up = job.groups.reduce(0) { $0 + ($1.uploaded ?? 0) }
        let skipped = job.groups.reduce(0) { $0 + ($1.skipped ?? 0) }
        let failed = job.groups.reduce(0) { $0 + ($1.failed ?? 0) }
        let conforming = job.groups.allSatisfy { $0.conforming }
        var lines: [String] = []
        for g in job.groups where !g.mirror {
            let where_ = g.collection.isEmpty ? g.folder : "\(g.folder)/\(g.collection).collection"
            lines.append("\(g.uploaded ?? 0) uploaded to \(where_)\(g.collectionNew == true ? " (new collection)" : "")\((g.skipped ?? 0) > 0 ? ", \(g.skipped!) skipped" : "")\((g.failed ?? 0) > 0 ? ", \(g.failed!) failed" : "")\((g.fileDated ?? 0) > 0 ? " · \(g.fileDated!) dated by file date" : "")")
        }
        for (dest, gs) in mirrorDests(job) {
            func n(_ k: (FRGroup) -> Int?) -> Int { return gs.reduce(0) { $0 + (k($1) ?? 0) } }
            let folders = gs.filter { $0.unit != nil }
            let dated = gs.reduce(0) { $0 + ($1.fileDated ?? 0) }
            lines.append("\(n { $0.uploaded }) uploaded to \(dest)\(folders.isEmpty ? "" : " (\(folders.count) folder(s)\(gs[0].folderNew == true ? ", new" : ""))")\(n { $0.skipped } > 0 ? ", \(n { $0.skipped }) skipped" : "")\(n { $0.failed } > 0 ? ", \(n { $0.failed }) failed" : "")\(dated > 0 ? " · placed by file date (no capture date)" : "")")
        }
        let opened = openNext(job, &lines, up: up, skipped: skipped, failed: failed)
        job.summary = ["title": "Done", "text": lines.joined(separator: "\n"), "uploaded": up, "skipped": skipped, "failed": failed,
                       "opened": opened.isEmpty ? NSNull() : opened.joined(separator: ", ") as Any, "conforming": conforming]
        record(job, "done")
        if failed == 0 { clearRunRecord() }          // alpha.164: kept when files failed - dropping again goes on
        job.stage = "done"
        services.log("FROUTER-2 Elvis drop done: \(up) uploaded, \(skipped) skipped, \(failed) failed", warn: failed > 0)
        say(job, "Done: \(up) uploaded\(failed > 0 ? ", \(failed) failed" : "")")
    }

    private func openNext(_ job: FRJob, _ lines: inout [String], up: Int, skipped: Int, failed: Int) -> [String] {
        let targets = job.zone["then_open"] as? [J] ?? []
        if targets.isEmpty || (up == 0 && skipped == 0) { return [] }
        if failed > 0 && FR.str(job.zone["open_when"]) != "always" {
            lines.append("Didn't open \(targets.map { FR.str($0["name"]) }.joined(separator: ", ")) because \(failed) file(s) failed.")
            return []
        }
        var opened: [String] = []
        var folderSet = Set(job.units.filter { $0.kind == "folder" }.map { $0.src })
        for f in job.files where f.rel.isEmpty && (f.unit == nil || job.units[f.unit!].kind == "file") { folderSet.insert(FR.dir(f.path)) }
        let context: J = ["folders": folderSet.sorted(), "paths": Array(job.files.map { $0.path }.prefix(2000)), "source": "File Router",
                          "zone": FR.str(job.zone["name"])]
        for t in targets {
            let ref = FR.str(t["ref"]), name = FR.str(t["name"])
            let kind: Any = FR.str(t["kind"]) == "module" ? "module" as Any : (ref.isEmpty ? NSNull() as Any : "app" as Any)
            let r = services.openTarget(["ref": ref, "name": name, "kind": kind, "context": context])
            if FR.truthy(r["opened"]) { opened.append(name) } else { lines.append("Couldn't open \(name): \(FR.str(r["error"]))") }
        }
        return opened
    }

    private func record(_ job: FRJob, _ stage: String) {
        var dests = job.groups.filter { !$0.mirror }.map { "\($0.folder)/\($0.collection.isEmpty ? "" : $0.collection + ".collection")" }
        dests += mirrorDests(job).map { $0.0 + "/" }
        let entry: J = ["when": FR.now("yyyy-MM-dd HH:mm"), "zone": FR.str(job.zone["name"]), "stage": stage, "files": job.files.count,
                        "dry_run": job.dryRun, "destinations": dests, "summary": FR.str(job.summary?["text"]),
                        "seconds": Int(Date().timeIntervalSince(job.started).rounded())]
        var lines: [String] = []
        if let d = FRConfig.read(FREngine.historyPath), let text = String(data: d, encoding: .utf8) {
            lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        }
        lines = Array(lines.suffix(FREngine.historyKeep - 1))
        lines.append(FR.json(entry))
        if !services.writeShared(FREngine.historyPath, lines.joined(separator: "\n") + "\n") {
            services.log("W-FROUTER-5 the History could not be saved", warn: true)
        }
    }

    // MARK: Connection test (Settings)

    func testConnection() throws -> J {
        let s = settings
        let (user, pw) = try services.credential(name: FR.str(s["login_name"]), purpose: "Upload files to Elvis (\(FR.str(s["server"]))) as you.", reenter: false, message: nil)
        let e = try services.makeElvis(FR.str(s["server"]))
        let info = try e.login(user, pw)
        func deepExists(_ p: String) throws -> Bool {
            let parts = p.split(separator: "/").map(String.init)
            var acc = ""
            for x in parts { acc += "/" + x; if try !e.folderExists(acc) { return false } }
            return !parts.isEmpty
        }
        func checkTree(_ root: String, _ cats: [J]) throws -> (Bool, [J]) {
            let rootOK = root.contains("/") ? try e.folderExists(root) : false
            var out: [J] = []
            for c in cats {
                let path = FR.str(c["path"])
                if path.hasPrefix("/") {
                    var fixed: [String] = []
                    for x in path.split(separator: "/", omittingEmptySubsequences: false).dropFirst() { if x.contains("{") { break }; fixed.append(String(x)) }
                    let p = "/" + fixed.joined(separator: "/")
                    out.append(["cat": FR.str(c["cat"]), "folder": p, "exists": fixed.isEmpty ? true : try deepExists(p)])
                } else {
                    let p = "\(root)/\(FR.str(c["folder"]))"
                    out.append(["cat": FR.str(c["cat"]), "folder": p, "exists": rootOK ? try e.folderExists(p) : false])
                }
            }
            return (rootOK, out)
        }
        let (rootOK, cats) = try checkTree(FR.str(s["root"]), s["categories"] as? [J] ?? [])
        var trees: [J] = []
        for z in s["zones"] as? [J] ?? [] where FR.str(z["mode"]) == "tree" {
            let (ok, zc) = try checkTree(FR.str(z["root"]), z["categories"] as? [J] ?? [])
            trees.append(["zone": FR.str(z["name"]), "root": FR.str(z["root"]), "root_exists": ok, "categories": zc])
        }
        e.logout()
        return ["server_version": info["serverVersion"] ?? NSNull(), "username": user, "root": FR.str(s["root"]),
                "root_exists": rootOK, "categories": cats, "trees": trees]
    }
}

/// A value shared between threads.
final class FRLocked<T> {
    private let lock = NSLock()
    private var v: T
    init(_ value: T) { v = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

/// alpha.157: how a paced job is going - files started, the time a file takes to send - for the "about X left".
final class FRPaceClock {
    let pace: Double
    let total: Int
    private(set) var started = 0
    private var sent = 0
    private var sendTime: Double = 0
    private var fileStart: Date?

    init(pace: Double, total: Int) { self.pace = pace; self.total = total }

    func fileStarted() { started += 1; fileStart = Date() }
    func fileEnded(counted: Bool = true) {
        if counted, let t = fileStart { sendTime += Date().timeIntervalSince(t); sent += 1 }
        fileStart = nil
    }

    /// " - about 42 min left" once a file has been sent; "" before (or for a job of one file).
    func left(done: Int) -> String {
        guard sent > 0, total > 1, done < total else { return "" }
        let rest = FRPace.estimate(files: total - done, pace: pace, perFile: sendTime / Double(sent)) + (done > 0 && pace > 0 ? pace : 0)
        return " \u{2014} about \(FRPace.human(rest)) left"
    }
}
