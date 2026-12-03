// BDCore.swift - BinderDrop plugin: the engine, ported from BinderDrop 1.4.3's server.py. Watches a folder
// of photos; for every new photo InDesign makes a binder page: its own PDF, plus either one growing
// InDesign binder or one InDesign file per photo; 4-up / 3-up pages; Sequencing; revisions (_R, _RA...).
// InDesign makes the pages; every other change (Links copies, folders, BinderDrop's own settings and state,
// the combined PDF put together from the pages' PDFs) is done by PhotoLab.
// alpha.70 (user): earlier versions stay where they are, beside the new _R, _RA, _RB ... versions (they no
// longer move into "z_Previous Versions"; only replaced Links copies still go to Links/z_Previous Versions).

import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

final class BDCore {
    let env: BDEnv
    let st = BDStore()
    private(set) var logLines: [J] = []
    private let logLock = NSLock()
    let taskLock = NSRecursiveLock()          // one page / binder action at a time
    private let idLock = NSLock()             // one InDesign conversation at a time
    private var queue: [(String, String)] = []
    private let qLock = NSLock()
    private let qSem = DispatchSemaphore(value: 0)
    private let busyBox = BDBox("")
    var busy: String { get { return busyBox.value } set { busyBox.value = newValue } }
    /// alpha.70: shown over the whole window while a binder closed in InDesign is being read back and its
    /// changed pages made again (the user can't change anything meanwhile).
    private let updatingBox = BDBox("")
    var updating: String { get { return updatingBox.value } set { updatingBox.value = newValue } }

    init(env: BDEnv) { self.env = env }

    func start(watching: Bool = true, working: Bool = true) {
        for t in st.load() { put(t.0, t.1) }
        if watching { let w = Thread { [weak self] in self?.watcher() }; w.name = "BinderDrop watcher"; w.start() }
        if working { let k = Thread { [weak self] in self?.worker() }; k.name = "BinderDrop worker"; k.start() }
        log("BinderDrop \(BDState.version) started in PhotoLab")
    }

    // MARK: Basics

    func put(_ kind: String, _ id: String) {
        qLock.lock(); queue.append((kind, id)); qLock.unlock()
        qSem.signal()
    }
    var queueSize: Int { qLock.lock(); defer { qLock.unlock() }; return queue.count }

    func save() {
        let a = env.writeShared(BDState.settingsPath, BD.json(st.settingsCopy(), pretty: true))
        let b = env.writeShared(BDState.statePath, BD.json(st.stateJSON(), pretty: true))
        if !(a && b) { env.log("W-BDROP-1 BinderDrop's settings or state could not be saved", warn: true) }
    }

    func log(_ msg: String, _ level: String = "info") {
        logLock.lock()
        logLines.append(["t": BD.now("HH:mm:ss"), "level": level, "msg": msg])
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
        logLock.unlock()
    }
    var recentLog: [J] { logLock.lock(); defer { logLock.unlock() }; return Array(logLines.suffix(150)) }
    func clearLog() { logLock.lock(); logLines.removeAll(); logLock.unlock() }

    func notify(_ title: String, _ msg: String) { if st.on("notify") { env.notify(title, msg) } }

    var outDir: String { return st.set("output_folder") }

    static func uniqueBase(_ env: BDEnv, _ outDir: String, _ stem: String) -> String {
        var base = stem, n = 2
        while [".pdf", ".indd", ".idml"].contains(where: { env.exists(BD.join(outDir, base + $0)) }) { base = "\(stem)_\(n)"; n += 1 }
        return base
    }

    /// Moves a superseded file into "z_Previous Versions" next to it. Returns where it went.
    @discardableResult
    func retire(_ path: String, _ newName: String? = nil) -> String {
        if path.isEmpty || !env.exists(path) { return "" }
        return env.moveTo(path, folder: BD.join(BD.dir(path), BDState.prev), name: newName ?? BD.base(path)) ?? ""
    }

    static func fileHash(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { h.closeFile() }
        #if canImport(CommonCrypto)
        var ctx = CC_SHA1_CTX()
        CC_SHA1_Init(&ctx)
        while true {
            let d = h.readData(ofLength: 1 << 20)
            if d.isEmpty { break }
            d.withUnsafeBytes { p in _ = CC_SHA1_Update(&ctx, p.baseAddress, CC_LONG(d.count)) }
        }
        var out = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CC_SHA1_Final(&out, &ctx)
        return out.map { String(format: "%02x", $0) }.joined()
        #else
        var a: UInt64 = 0xcbf29ce484222325           // test builds without CommonCrypto: FNV-1a
        while true {
            let d = h.readData(ofLength: 1 << 20)
            if d.isEmpty { break }
            for b in d { a = (a ^ UInt64(b)) &* 0x100000001b3 }
        }
        return String(a, radix: 16)
        #endif
    }

    // MARK: InDesign

    @discardableResult
    func runIndesign(_ job: J, timeout: Double = 900) throws -> J {
        idLock.lock(); defer { idLock.unlock() }
        let res = try env.indesign(job, timeout: timeout)
        for line in res["log"] as? [Any] ?? [] { log("InDesign: " + BD.str(line), "warn") }
        if !BD.truthy(res["ok"]) {
            throw BDError(BD.truthy(res["error"]) ? BD.str(res["error"]) : "InDesign reported a failure", BD.str(res["code"]))
        }
        if BD.truthy(res["version"]) { st["indesign_version"] = res["version"] }
        return res
    }

    func refreshPresets() throws {
        let res = try runIndesign(["action": "ping"], timeout: 180)
        st["presets"] = res["presets"] ?? [Any]()
        save()
        log("Connected to InDesign \(BD.str(st["indesign_version"])) - \((st["presets"] as? [Any] ?? []).count) PDF presets")
    }

    // MARK: Is the copy finished?

    static func looksComplete(_ path: String, _ size: Int64) -> Bool {
        let ext = BD.splitext(path).1.lowercased()
        guard let f = FileHandle(forReadingAtPath: path) else { return false }
        defer { f.closeFile() }
        let head = [UInt8](f.readData(ofLength: 16))
        if ext == ".jpg" || ext == ".jpeg" {
            if head.count < 2 || head[0] != 0xFF || head[1] != 0xD8 { return false }
            f.seek(toFileOffset: UInt64(max(0, size - 4096)))
            var tail = [UInt8](f.readDataToEndOfFile())
            let whole = tail
            while let l = tail.last, [0, 13, 10, 9, 32].contains(l) { tail.removeLast() }
            if tail.count >= 2 && tail[tail.count - 2] == 0xFF && tail[tail.count - 1] == 0xD9 { return true }
            let last = Array(whole.suffix(2048))
            if last.count >= 2 { for i in 0..<(last.count - 1) where last[i] == 0xFF && last[i + 1] == 0xD9 { return true } }
            return false
        }
        if ext == ".png" {
            f.seek(toFileOffset: UInt64(max(0, size - 64)))
            return String(decoding: f.readDataToEndOfFile(), as: UTF8.self).contains("IEND")
        }
        if ext == ".tif" || ext == ".tiff" { return tiffComplete(f, head, size) }
        return true
    }

    static func tiffComplete(_ f: FileHandle, _ head: [UInt8], _ size: Int64) -> Bool {
        guard head.count >= 8 else { return true }
        let le: Bool
        if head[0] == 0x49 && head[1] == 0x49 { le = true } else if head[0] == 0x4D && head[1] == 0x4D { le = false } else { return true }
        func u16(_ b: [UInt8], _ o: Int) -> Int { return le ? Int(b[o]) | Int(b[o + 1]) << 8 : Int(b[o]) << 8 | Int(b[o + 1]) }
        func u32(_ b: [UInt8], _ o: Int) -> Int {
            return le ? Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
                      : Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
        }
        if u16(head, 2) != 42 { return true }
        let off = u32(head, 4)
        if Int64(off + 2) > size { return false }
        f.seek(toFileOffset: UInt64(off))
        let nb = [UInt8](f.readData(ofLength: 2))
        guard nb.count == 2 else { return false }
        let n = u16(nb, 0)
        if Int64(off + 2 + 12 * n + 4) > size { return false }
        let ifd = [UInt8](f.readData(ofLength: 12 * n))
        guard ifd.count == 12 * n else { return false }
        var entries: [Int: (Int, Int, [UInt8])] = [:]
        for i in 0..<n {
            let o = i * 12
            entries[u16(ifd, o)] = (u16(ifd, o + 2), u32(ifd, o + 4), Array(ifd[(o + 8)..<(o + 12)]))
        }
        func values(_ tag: Int) -> [Int]? {
            guard let (typ, cnt, val) = entries[tag] else { return nil }
            guard let w = [3: 2, 4: 4][typ], cnt <= 200000 else { return nil }
            func read(_ b: [UInt8]) -> [Int] { return (0..<cnt).map { w == 2 ? u16(b, $0 * 2) : u32(b, $0 * 4) } }
            if w * cnt <= 4 { return read(val) }
            let p = u32(val, 0)
            if Int64(p + w * cnt) > size { return [] }
            f.seek(toFileOffset: UInt64(p))
            let b = [UInt8](f.readData(ofLength: w * cnt))
            return b.count == w * cnt ? read(b) : []
        }
        for (ot, ct) in [(273, 279), (324, 325)] where entries[ot] != nil && entries[ct] != nil {
            guard let offs = values(ot), let cnts = values(ct) else { return true }
            if offs.isEmpty || offs.count != cnts.count { return false }
            return Int64(zip(offs, cnts).map { $0 + $1 }.max() ?? 0) <= size
        }
        return true
    }

    // MARK: Watching

    func exts() -> Set<String> {
        return Set(st.set("extensions").components(separatedBy: ",").map { BD.strip($0).lowercased() }.filter { !$0.isEmpty }
            .map { "." + String($0.drop(while: { $0 == "." })) })
    }

    /// [path: [size, mtime, inode]] of the photos in the watch folder.
    func scan(_ folder: String) -> [String: [Any]] {
        let allowed = exts()
        var out: [String: [Any]] = [:]
        if folder.isEmpty || !BD.isDir(folder) { return out }
        let outDirAbs = BD.normpath(outDir.isEmpty ? "/nonexistent" : outDir)
        let sub = st.on("include_subfolders")
        var stack = [folder]
        while let dir = stack.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for name in names.sorted() {
                let p = BD.join(dir, name)
                guard let a = try? FileManager.default.attributesOfItem(atPath: p) else { continue }
                if (a[.type] as? FileAttributeType) == .typeDirectory {
                    if sub && !name.hasPrefix(".") && name != BDState.prev && BD.normpath(p) != outDirAbs { stack.append(p) }
                    continue
                }
                if name.hasPrefix(".") || !allowed.contains(BD.splitext(name).1.lowercased()) { continue }
                guard let st2 = try? FileManager.default.attributesOfItem(atPath: p) else { continue }
                let size = (st2[.size] as? NSNumber)?.int64Value ?? 0
                let mt = ((st2[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
                let ino = (st2[.systemFileNumber] as? NSNumber)?.int64Value ?? 0
                out[p] = [size, (mt * 1000).rounded() / 1000, ino]
            }
        }
        return out
    }

    static func num(_ v: Any?) -> Double? {
        guard let v = v, !(v is NSNull), !BD.isBool(v) else { return nil }
        if let n = v as? NSNumber { return n.doubleValue }
        if let i = v as? Int { return Double(i) }
        if let d = v as? Double { return d }
        if let i = v as? Int64 { return Double(i) }
        return nil
    }

    static func sigSame(_ stored: Any?, _ cur: [Any]) -> Bool {
        guard let s = stored as? [Any], !s.isEmpty else { return false }
        if s.count == 2 {          // from BinderDrop 1.1 (size, whole-second mtime)
            return num(s[0]) == num(cur[0]) && Int(num(s[1]) ?? -1) == Int(num(cur[1]) ?? -2)
        }
        return s.count == cur.count && zip(s, cur).allSatisfy { num($0) == num($1) }
    }

    func recordsByPath() -> [String: D] {
        var d: [String: D] = [:]
        for r in st.records { d[r.s("source")] = r }
        return d
    }

    // MARK: alpha.64 - noticing the binder was closed in InDesign (user: "auto-detect when the indesign file
    // is closed again ... and Resume Building by itself")

    /// InDesign's lock file for an open document: "~" + the document name (shortened if long) + "~" + a few
    /// characters + ".idlk", beside the document. Does `lockName` belong to a document called `stem`?
    static func lockMatches(_ lockName: String, inddStem stem: String) -> Bool {
        let l = lockName.lowercased()
        guard l.hasPrefix("~"), l.hasSuffix(".idlk") else { return false }
        let inner = l.dropFirst()
        guard let tilde = inner.firstIndex(of: "~") else { return false }
        let part = String(inner[..<tilde])
        return !part.isEmpty && stem.lowercased().hasPrefix(part)
    }

    private struct EditWatch { var lockSeen = false; var missingSince: Double? = nil; var nextAsk: Double = 0 }
    private var editWatch: [String: EditWatch] = [:]
    private let editWatchLock = NSLock()

    func forgetEditWatch(_ id: String) { editWatchLock.lock(); editWatch[id] = nil; editWatchLock.unlock() }

    /// Each watcher round: a binder open for editing whose lock file is gone (or, if no lock file was ever
    /// seen, every 15 s) is checked with InDesign itself - only if InDesign is running, so it is never
    /// started for this - and when it is closed there, building resumes by itself.
    /// Returns the binders resumed (the self-test).
    @discardableResult
    func checkEditing(now: Double = Date().timeIntervalSince1970) -> [String] {
        var resumed: [String] = []
        for b in st.binders where b.s("status") == "editing" {
            let id = b.s("id"), indd = b.s("indd")
            editWatchLock.lock(); var w = editWatch[id] ?? EditWatch(); editWatchLock.unlock()
            let dir = BD.dir(indd), stem = BD.splitext(BD.base(indd)).0
            let locked = env.listNames(dir).contains { BDCore.lockMatches($0, inddStem: stem) }
            var askNow = false
            if locked {
                if w.missingSince != nil { updating = "" }      // the lock came back (InDesign saved): not closed
                w.lockSeen = true
                w.missingSince = nil
            } else {
                let started = BDCore.num(b["edit_started"]) ?? 0
                if w.lockSeen {
                    if w.missingSince == nil {
                        w.missingSince = now
                        updating = "\(b.s("name")) was closed in InDesign. Updating the binder\u{2026}"   // alpha.70: the overlay, at once
                    }
                    askNow = now - (w.missingSince ?? now) >= 1 && now >= w.nextAsk     // gone a moment: ask InDesign
                } else {
                    askNow = now - started >= 20 && now >= w.nextAsk                      // never seen one: ask now and then
                }
            }
            if askNow {
                var closed = false
                if !env.indesignRunning() {
                    closed = true
                } else if let res = try? runIndesign(["action": "binder_status", "path": indd], timeout: 60) {
                    closed = !BD.truthy(res["open"])
                }
                w.nextAsk = now + 15
                if !closed && w.lockSeen { updating = "" }       // still open there after all
                if closed {
                    log("\(b.s("name")) was closed in InDesign: building again")
                    if updating.isEmpty { updating = "\(b.s("name")) was closed in InDesign. Updating the binder\u{2026}" }
                    let r = binderAction("resume", ["binder": id])
                    updating = ""
                    if BD.truthy(r["error"]) { log("Could not resume building \(b.s("name")): \(BD.str(r["error"]))", "warn") }
                    else { resumed.append(id) }
                    forgetEditWatch(id)
                    continue
                }
            }
            editWatchLock.lock(); editWatch[id] = w; editWatchLock.unlock()
        }
        return resumed
    }

    private func watcher() {
        var obs: [String: ([Any], Double)] = [:]
        var waited = Set<String>()
        while true {
            let interval = max(1, BD.int(st.settingsCopy()["poll_seconds"]) ?? 2)
            let settle = max(2.0, BDCore.num(st.settingsCopy()["settle_seconds"]) ?? 5)
            Thread.sleep(forTimeInterval: Double(interval))
            checkEditing()
            if !st.watching { obs = [:]; continue }
            let folder = st.set("watch_folder")
            if !BD.isDir(folder) { continue }
            let now = Date().timeIntervalSince1970
            let current = scan(folder)
            let byPath = recordsByPath()
            for p in Array(obs.keys) where current[p] == nil { obs.removeValue(forKey: p) }
            let order = current.sorted { a, b in
                let ma = BDCore.num(a.value[1]) ?? 0, mb = BDCore.num(b.value[1]) ?? 0
                return ma != mb ? ma < mb : BD.base(a.key).lowercased() < BD.base(b.key).lowercased()
            }
            for (p, sig) in order {
                guard let o = obs[p], BDCore.sigSame(o.0, sig) else { obs[p] = (sig, now); continue }
                if now - o.1 < settle || now - (BDCore.num(sig[1]) ?? now) < settle || BDCore.num(sig[0]) == 0 { continue }
                handleStable(p, sig, byPath[p], stableFor: now - o.1, waited: &waited)
            }
        }
    }

    func handleStable(_ path: String, _ sig: [Any], _ rec: D?, stableFor: Double, waited: inout Set<String>) {
        if let r = rec, BDCore.sigSame(r["sig"], sig) { return }
        if rec == nil {
            if BDCore.sigSame((st["baseline"] as? J)?[path], sig) || BDCore.sigSame((st["seen"] as? J)?[path], sig) { return }
        }
        if let r = rec, r.s("status") == "working" { return }
        let key = path + "\u{0}" + sig.map { BD.str($0) }.joined(separator: ",")
        if !BDCore.looksComplete(path, Int64(BDCore.num(sig[0]) ?? 0)) {
            if stableFor < 60 {
                if !waited.contains(key) { waited.insert(key); log("Waiting for \(BD.base(path)) to finish copying") }
                return
            }
            log("\(BD.base(path)) still looks incomplete after a minute; using it anyway", "warn")
        }
        waited.remove(key)
        guard let r = rec else { enqueue(path, sig); return }
        if r.s("status") == "queued" { r["sig"] = sig; r["size"] = sig[0]; return }
        guard let h = BDCore.fileHash(path) else { return }
        if !r.s("hash").isEmpty && h == r.s("hash") { r["sig"] = sig; save(); return }
        r["sig"] = sig; r["size"] = sig[0]; r["hidden"] = false; r["error"] = ""
        if r.s("status") == "done" {
            r["rev"] = r.i("rev") + 1
            r["note"] = ""
            log("Updated photo: \(r.s("name")) - making \(r.s("stem") + BDNames.revSuffix(r.i("rev")))")
        } else {
            log("Photo changed: \(r.s("name")) - trying again")
        }
        r["status"] = "queued"
        r["updated"] = BD.nowISO()
        save()
        put("make", r.s("id"))
    }

    func enqueue(_ path: String, _ sig: [Any]) {
        var rec: J = ["id": BD.newID(12), "source": path, "name": BD.base(path), "size": sig[0], "mtime": sig[1],
                      "status": "queued", "added": BD.nowISO()]
        for (k, v) in BDState.recDefaults { rec[k] = v }
        rec["sig"] = sig
        let d = D(rec)
        st.addRecord(d)
        save()
        put("make", d.s("id"))
        log("New photo: \(d.s("name"))")
    }

    // MARK: Binders

    func find(_ id: String) -> D? { return st.records.first { $0.s("id") == id } }
    func findBinder(_ id: String) -> D? { return st.binders.first { $0.s("id") == id } }
    func findGroup(_ id: String) -> D? { return st.groups.first { $0.s("id") == id } }
    func thing(_ id: String) -> D? { return find(id) ?? findGroup(id) }

    func currentBinder() -> D? {
        guard let b = findBinder(st.currentBinder), ["open", "editing"].contains(b.s("status")) else { return nil }
        return b
    }

    func newBinder(_ stem: String) -> D {
        let out = outDir
        var name = BDNames.jobName(stem), n = 2
        let base = name
        let taken = Set(st.binders.map { $0.s("name") })
        while taken.contains(name) || env.exists(BD.join(out, name + ".indd")) { name = "\(base)_\(n)"; n += 1 }
        let b = D(["id": "b" + BD.newID(10), "name": name, "indd": BD.join(out, name + ".indd"), "status": "open", "pages": [Any](),
                   "combined": "", "combined_idml": "", "combined_rev": 0, "created": BD.nowISO(), "closed": "", "error": "",
                   "pending_work": false])
        st.addBinder(b)
        st.currentBinder = b.s("id")
        log("New binder: \(name)")
        return b
    }

    func applyBinderResult(_ b: D, _ res: J) {
        guard let ids = (res["binderIds"] as? [Any])?.map({ BD.str($0) }) else { return }
        let before = b.strings("pages")
        b["pages"] = ids
        trashRemovedPages(b, before: before, after: ids)
        let placed = Set(ids)
        for r in st.records {
            let pid = r.s("group").isEmpty ? r.s("id") : r.s("group")
            let g = findGroup(r.s("group"))
            let pending = !r.s("binder_pending").isEmpty || (g != nil && !g!.s("binder_pending").isEmpty)
            if r.s("binder") == b.s("id") && r.s("status") == "done" && !pending && !placed.contains(pid) {
                if !r.s("note").hasPrefix("Deleted from") { r["note"] = "Not in the binder any more (removed in InDesign)" }
            } else if r.s("binder") == b.s("id") && placed.contains(pid) && r.s("note").hasPrefix("Not in the binder") {
                r["note"] = ""
            }
        }
    }

    static let trash = "z_Trash"

    /// alpha.75 (user): pages gone from a binder - deleted in the Editing tab, or in InDesign while it was open
    /// for editing - have their PDFs (the latest and the earlier _R ... ones) moved into z_Trash in the output
    /// folder. Pages that only made way for a 4-up / 3-up page, or whose photo waits to go in, are not deleted.
    func trashRemovedPages(_ b: D, before: [String], after: [String]) {
        let kept = Set(after)
        var trashed = 0
        func toTrash(_ paths: [String]) {
            for p in paths where !p.isEmpty && env.exists(p) {
                if env.moveTo(p, folder: BD.join(outDir, BDCore.trash), name: BD.base(p)) != nil { trashed += 1 }
            }
        }
        for id in before where !kept.contains(id) {
            if let g = findGroup(id) {
                if g.b("gone") || !g.s("binder_pending").isEmpty { continue }
                toTrash([g.s("pdf")] + g.strings("versions"))
                g["pdf"] = ""; g["versions"] = [String]()
                g["note"] = "Deleted from \(b.s("name")); its PDFs are in \(BDCore.trash)"
                for r in groupPhotos(g) { r["note"] = g.s("note") }
            } else if let r = find(id) {
                if r.s("binder") != b.s("id") || !r.s("binder_pending").isEmpty { continue }
                if let g = findGroup(r.s("group")), !g.b("gone") { continue }      // made way for its 4-up / 3-up page
                toTrash([r.s("pdf")] + r.strings("versions"))
                r["pdf"] = ""; r["versions"] = [String]()
                r["note"] = "Deleted from \(b.s("name")); its PDFs are in \(BDCore.trash)"
            } else if var extra = b["extra_pdfs"] as? J, let p = extra[id] {
                toTrash([BD.str(p)])
                extra.removeValue(forKey: id)
                b["extra_pdfs"] = extra
            }
        }
        if trashed > 0 { log("\(before.count - before.filter { kept.contains($0) }.count) page(s) deleted from \(b.s("name")): \(trashed) PDF(s) moved to \(BDCore.trash)") }
    }

    func combinedPaths(_ b: D) -> (String, String) {
        let d = BD.join(outDir, "Combined")
        env.makeFolders([d])
        return (BD.join(d, b.s("name") + ".pdf"), st.on("make_idml") ? BD.join(d, b.s("name") + ".idml") : "")
    }

    func refreshCombined(_ b: D, _ reason: String) throws {
        if b.s("combined").isEmpty { return }
        let p = try makeCombined(b, force: false, closeAfter: b.s("status") == "closed")
        log("Combined PDF of \(b.s("name")) made again (\(reason)): \(BD.base(p)); the earlier one is kept beside it")
    }

    // MARK: alpha.70 - pages' own PDFs, the combined PDF from them, pages changed in InDesign

    /// The latest PDF of a binder page: its photo's or 4-up / 3-up page's, or (a page added in InDesign) the
    /// one BinderDrop exported for it.
    func pagePDF(_ b: D, _ id: String) -> String {
        if let g = findGroup(id), !g.b("gone") { return g.s("pdf") }
        if let r = find(id) { return r.s("pdf") }
        return BD.str((b["extra_pdfs"] as? J)?[id])
    }

    /// Where a page's next PDF goes, and what to record once it is made.
    func nextPagePDF(_ b: D, _ id: String) -> (String, () -> Void) {
        if let g = findGroup(id), !g.b("gone") {
            let rev = freeRev(g.s("base"), g.s("pdf").isEmpty ? g.i("rev") : g.i("rev") + 1, current: "")
            let pdf = BD.join(outDir, g.s("base") + BDNames.revSuffix(rev) + ".pdf")
            return (pdf, { if !g.s("pdf").isEmpty { g["versions"] = g.strings("versions") + [g.s("pdf")] }; g["rev"] = rev; g["pdf"] = pdf; g["updated"] = BD.nowISO() })
        }
        if let r = find(id) {
            let rev = freeRev(r.s("stem"), r.s("pdf").isEmpty ? r.i("rev") : r.i("rev") + 1, current: "")
            let pdf = BD.join(outDir, r.s("stem") + BDNames.revSuffix(rev) + ".pdf")
            return (pdf, { if !r.s("pdf").isEmpty { r["versions"] = r.strings("versions") + [r.s("pdf")] }; r["rev"] = rev; r["pdf"] = pdf; r["updated"] = BD.nowISO() })
        }
        // A page added in InDesign: "<binder>_added_<n>", then its own _R, _RA ...
        var bases = b["extra_bases"] as? J ?? [:]
        var base = BD.str(bases[id])
        if base.isEmpty {
            var n = bases.count + 1
            while true {
                base = "\(b.s("name"))_added_\(n)"
                if !env.exists(BD.join(outDir, base + ".pdf")) && !bases.values.contains(where: { BD.str($0) == base }) { break }
                n += 1
            }
            bases[id] = base
            b["extra_bases"] = bases
        }
        let rev = freeRev(base, 0, current: "")
        let pdf = BD.join(outDir, base + BDNames.revSuffix(rev) + ".pdf")
        return (pdf, { var e = b["extra_pdfs"] as? J ?? [:]; e[id] = pdf; b["extra_pdfs"] = e })
    }

    /// InDesign exports the given binder pages each to its own new PDF (the earlier ones stay).
    func exportPages(_ b: D, _ ids: [String], force: Bool, why: String) throws {
        if ids.isEmpty { return }
        var pages: [J] = [], done: [String: () -> Void] = [:]
        for id in ids {
            let (pdf, record) = nextPagePDF(b, id)
            pages.append(["id": id, "pdf": pdf])
            done[id] = record
        }
        busy = "Making \(ids.count == 1 ? "1 page" : "\(ids.count) pages") of \(b.s("name")) again"
        let res = try runIndesign(["action": "binder_pages", "path": b.s("indd"), "pages": pages, "preset": st.set("preset"),
                                   "force": force, "close_after": b.s("status") == "closed"], timeout: 3600)
        applyBinderResult(b, res)
        let made = (res["made"] as? [Any] ?? []).map { BD.str($0) }
        for id in made { done[id]?() }
        env.thumbsChanged(made)
        let names = made.map { BD.base(pagePDF(b, $0)) }
        log("\(why): \(names.joined(separator: ", "))")
    }

    /// Text -> short fingerprint (FNV-1a 64), for the pages' prints kept in BinderDrop's state.
    static func textHash(_ s: String) -> String {
        var a: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { a = (a ^ UInt64(b)) &* 0x100000001b3 }
        return String(a, radix: 16)
    }

    static func hashedPrints(_ p: Any?) -> J {
        var out: J = [:]
        for (k, v) in p as? J ?? [:] { out[k] = textHash(BD.str(v)) }
        return out
    }

    /// After the binder comes back from editing: the pages that look different now (or were added in
    /// InDesign) get new PDFs at once - only those.
    func exportChangedPages(_ b: D, _ syncRes: J, force: Bool) throws {
        let before = b["edit_prints"] as? J ?? [:]
        b["edit_prints"] = nil
        let after = BDCore.hashedPrints(syncRes["prints"])
        if before.isEmpty || after.isEmpty { return }
        let changed = b.strings("pages").filter { id in
            guard let now = after[id] else { return false }
            return BD.str(before[id]) != BD.str(now) || pagePDF(b, id).isEmpty
        }
        if changed.isEmpty { log("\(b.s("name")): no page was changed in InDesign"); return }
        try exportPages(b, changed, force: force, why: "Changed in InDesign, new PDF\(changed.count == 1 ? "" : "s") made")
    }

    /// The combined PDF: every page's latest own PDF, in BinderDrop's order for the binder, put together by
    /// PhotoLab - no export from InDesign (pages without a PDF of their own get one first). A new file, with
    /// the next _R, _RA ... ending after the first; the earlier ones stay. The IDML (a setting) still comes
    /// from InDesign.
    @discardableResult
    func makeCombined(_ b: D, force: Bool, closeAfter: Bool) throws -> String {
        let ids = b.strings("pages")
        if ids.isEmpty { throw BDError("\(b.s("name")) has no pages") }
        let missing = ids.filter { let p = pagePDF(b, $0); return p.isEmpty || !env.exists(p) }
        if !missing.isEmpty { try exportPages(b, missing, force: force, why: "Pages without a PDF of their own, PDF made") }
        let files = ids.map { pagePDF(b, $0) }
        if let bad = files.firstIndex(where: { $0.isEmpty || !env.exists($0) }) {
            throw BDError("Page \(bad + 1) of \(b.s("name")) has no PDF, so the combined PDF was not made")
        }
        let dir = BD.join(outDir, "Combined")
        env.makeFolders([dir])
        let rev = b.i("combined_rev")
        let name = b.s("name") + BDNames.revSuffix(rev)
        busy = "Putting the combined PDF of \(b.s("name")) together"
        let (made, err) = env.combinePDFs(files, folder: dir, name: name + ".pdf")
        guard let pdf = made else { throw BDError(err ?? "PhotoLab could not put the combined PDF together") }
        if !b.s("combined").isEmpty && b.s("combined") != pdf { b["combined_versions"] = b.strings("combined_versions") + [b.s("combined")] }
        b["combined"] = pdf
        b["combined_rev"] = rev + 1
        if st.on("make_idml") {
            let idml = BD.join(dir, name + ".idml")
            if !env.exists(idml) {
                let res = try runIndesign(["action": "binder_export", "path": b.s("indd"), "pdf": "", "idml": idml,
                                           "preset": st.set("preset"), "force": force, "close_after": closeAfter], timeout: 3600)
                applyBinderResult(b, res)
                b["combined_idml"] = idml
            }
        } else if closeAfter {
            try runIndesign(["action": "binder_close", "path": b.s("indd"), "force": force])
        }
        return pdf
    }

    // MARK: 4-up / 3-up pages

    func pageLayoutSetting() -> (String, String) {
        let v = st.set("page_layout")
        if v == "4up" { return ("4up", "left") }
        if v == "3up-left" || v == "3up-right" { return ("3up", String(v.split(separator: "-")[1])) }
        return ("single", "left")
    }

    func groupPhotos(_ g: D) -> [D] {
        let slots = g.strings("slots")
        let order = slots.filter { !$0.isEmpty } + g.strings("members").filter { !slots.contains($0) }
        var out: [D] = []
        for rid in order { if let r = find(rid), !out.contains(where: { $0 === r }) { out.append(r) } }
        return out
    }

    func groupCaption(_ recs: [J], _ cfg: J? = nil) -> String {
        let c = BDNames.captionConfig(st.settingsCopy(), cfg)
        if BD.str(c["caption_mode"]) == "custom" && !BD.strip(BD.str(c["caption_before"])).isEmpty {
            return BD.strip(BD.strip(BD.str(c["caption_before"])) + BD.str(c["caption_after"]))
        }
        var names: [String: Int] = [:]
        for r in recs {
            let stem = BD.str(r["stem"]).isEmpty ? BD.splitext(BD.str(r["name"])).0 : BD.str(r["stem"])
            names[BDNames.jobName(stem), default: 0] += 1
        }
        var name = "Untitled", best = 0
        for k in names.keys.sorted() where names[k]! > best { name = k; best = names[k]! }      // Python's max(sorted(...))
        var text = BDNames.applyReplacements(name, on: BD.truthy(c["replace_on"]), terms: BD.str(c["replace_terms"]))
        text = BD.strip(BDNames.tidy(BDNames.applyExclusions(text, on: BD.truthy(c["exclude_on"]), terms: BD.str(c["exclude_terms"]))), BDNames.seps)
        return text.isEmpty ? name : text
    }

    func groupBase(_ name: String) -> String {
        let used = Set(st.groups.map { $0.s("base") }.filter { !$0.isEmpty })
        var n = 1
        while true {
            let base = String(format: "%@_p%02d", name, n)
            if !used.contains(base) && ![".pdf", ".indd", ".idml"].contains(where: { env.exists(BD.join(outDir, base + $0)) }) { return base }
            n += 1
        }
    }

    func newGroup(_ layout: String, _ side: String, _ binderID: String, _ members: [String], filling: Bool = false,
                  anchor: String = "", remove: [String] = []) -> D {
        var g: J = ["id": "g" + BD.newID(11)]
        for (k, v) in BDState.groupDefaults { g[k] = v }
        g["layout"] = layout; g["side"] = side; g["binder"] = binderID; g["members"] = members; g["filling"] = filling
        g["anchor"] = anchor; g["remove"] = remove; g["added"] = BD.nowISO(); g["updated"] = BD.nowISO()
        g["slots"] = [String](repeating: "", count: BDState.capacity[layout] ?? 4)
        let d = D(g)
        st.addGroup(d)
        return d
    }

    func imagePath(_ r: D) -> String {
        if st.on("copy_links") {
            let cand = BD.join(BD.join(outDir, "Links"), r.s("name"))
            if env.exists(cand) { return cand }
        }
        return r.s("source")
    }

    /// The page's current PDF / .indd / .idml become earlier versions: they stay where they are (alpha.70)
    /// and are remembered. Returns {kind: [was, is]} for Undo.
    @discardableResult
    func retireOutputs(_ o: D) -> J {
        var kept: J = [:]
        for k in ["pdf", "indd", "idml"] {
            let p = o.s(k)
            if !p.isEmpty && env.exists(p) {
                o["versions"] = o.strings("versions") + [p]
                kept[k] = [p, p]
            }
            o[k] = ""
        }
        return kept
    }

    func restoreOutputs(_ o: D, _ moved: J?) -> Bool {
        guard let m = moved, !m.isEmpty else { return false }
        var ok = true
        for (k, v) in m {
            let pair = (v as? [Any] ?? []).map { BD.str($0) }
            guard pair.count == 2 else { ok = false; continue }
            let (orig, dest) = (pair[0], pair[1])
            if orig == dest {
                // kept in place (alpha.70): it is the current one again
                if env.exists(orig) { o[k] = orig; o["versions"] = o.strings("versions").filter { $0 != orig } } else { ok = false }
                continue
            }
            if env.exists(dest) && !env.exists(orig), let back = env.moveTo(dest, folder: BD.dir(orig), name: BD.base(orig)), back == orig {
                o[k] = orig
                o["versions"] = o.strings("versions").filter { $0 != dest }
            } else {
                ok = false
            }
        }
        return ok
    }

    func binderTarget(_ b: D, _ pageID: String, atID: String?, removeIDs: [String]?, expect: Bool = false, force: Bool = false) -> J {
        return ["path": b.s("indd"), "id": pageID, "at_id": atID ?? NSNull(), "remove_ids": removeIDs ?? NSNull(),
                "expect_anchor": expect, "force": force, "close_after": b.s("status") == "closed"]
    }

    func noteBinderProblem(_ o: D, _ b: D, _ res: J, _ what: String) {
        if BD.str(res["binder_code"]) == "BUSY" {
            o["note"] = "\(b.s("name")) is open in InDesign; the page goes in when it's closed"
        } else {
            o["note"] = "Binder not updated: \(BD.str(res["binder_error"]))"
        }
        log("Binder \(b.s("name")) not updated for \(what): \(BD.str(res["binder_error"]))", "warn")
    }

    var templatePath: String = ""      // StillsPhotoPage_base.idml, set by the plugin

    @discardableResult
    func buildGroup(_ g: D, revision: Bool = false, binderOnly: Bool = false, force: Bool = false) throws -> D {
        let recs = g.strings("members").compactMap { find($0) }
        if recs.isEmpty { throw BDError("This page has no photos") }
        g["caption"] = groupCaption(recs.map { $0.v })
        if g.s("base").isEmpty {
            g["base"] = groupBase(groupCaption(recs.map { $0.v }, ["caption_mode": "filename", "exclude_on": false, "replace_on": false]))
        }
        if revision && !binderOnly { retireOutputs(g); g["rev"] = g.i("rev") + 1 }
        if !binderOnly { g["rev"] = freeRev(g.s("base"), g.i("rev"), current: g.s("pdf")) }
        let stem = g.s("base") + BDNames.revSuffix(g.i("rev"))
        let singleMode = st.set("mode") != "binder"
        var page: J = ["layout": g.s("layout"), "side": g.s("side"), "auto": g.b("auto")]
        if g.b("auto") {
            page["photos"] = recs.map { ["id": $0.s("id"), "path": imagePath($0)] as J }
        } else {
            page["slots"] = g.strings("slots").map { i -> Any in
                if !i.isEmpty, let r = find(i) { return ["id": i, "path": imagePath(r)] as J }
                return NSNull()
            }
        }
        var job: J = ["action": "make", "base_template": templatePath, "page": page, "caption": g.s("caption"),
                      "preset": st.set("preset"), "layout": BDState.layout,
                      "pdf": binderOnly ? "" : BD.join(outDir, stem + ".pdf"), "indd": "", "idml": ""]
        if singleMode && !binderOnly {
            job["indd"] = BD.join(outDir, stem + ".indd")
            if st.on("make_idml") { job["idml"] = BD.join(outDir, stem + ".idml") }
        }
        let b = g.s("binder").isEmpty ? nil : findBinder(g.s("binder"))
        if let b = b {
            if b.s("status") == "editing" {
                g["binder_pending"] = "1"
            } else {
                g["binder_pending"] = ""
                job["binder"] = binderTarget(b, g.s("id"), atID: g.s("anchor").isEmpty ? nil : g.s("anchor"),
                                             removeIDs: [g.s("id")] + g.strings("remove"), expect: !g.s("anchor").isEmpty, force: force)
            }
        }
        busy = "\(g.s("layout") == "4up" ? "4-up" : "3-up") page \(stem)"
        let res = try runIndesign(job)
        let cap = BDState.capacity[g.s("layout")] ?? 4
        var slots = (res["slots"] as? [Any])?.map { BD.str($0) } ?? g.strings("slots")
        slots = Array((slots + [String](repeating: "", count: cap)).prefix(cap))
        g["slots"] = slots
        for (rid, o) in res["orientations"] as? J ?? [:] { find(rid)?["orientation"] = BD.str(o) }
        if !binderOnly { g["pdf"] = job["pdf"]; g["indd"] = job["indd"]; g["idml"] = job["idml"] }
        g["note"] = ""; g["error"] = ""; g["updated"] = BD.nowISO()
        if let b = b {
            if !g.s("binder_pending").isEmpty {
                g["note"] = "Goes into \(b.s("name")) when you resume building"
            } else if BD.truthy(res["binder_error"]) {
                g["binder_pending"] = "1"
                noteBinderProblem(g, b, res, g.s("base"))
                if binderOnly && BD.str(res["binder_code"]) == "BUSY" { throw BDError(BD.str(res["binder_error"]), "BUSY") }
            } else {
                g["anchor"] = ""; g["remove"] = [String]()
                applyBinderResult(b, res)
                if b.s("status") == "closed" { try refreshCombined(b, "\(g.s("base")) updated") }
            }
        }
        g["status"] = "done"
        for r in recs { r["binder"] = g.s("binder"); r["group"] = g.s("id"); r["binder_pending"] = "" }
        env.thumbsChanged([g.s("id")])
        log("Page \(stem): " + groupPhotos(g).map { $0.s("name") }.joined(separator: ", "))
        return g
    }

    func fillingGroup(_ layout: String, _ side: String) -> D? {
        guard let g = findGroup(st.filling), !g.b("gone"), g.b("filling"), g.s("layout") == layout, layout != "3up" || g.s("side") == side else { return nil }
        if g.strings("members").count >= (BDState.capacity[layout] ?? 4) { return nil }
        if st.set("mode") == "binder" {
            guard let cur = currentBinder(), g.s("binder") == cur.s("id") else { return nil }
        } else if !g.s("binder").isEmpty {
            return nil
        }
        return g
    }

    // MARK: Making pages

    /// Checks the photo, keeps its earlier versions, refreshes its Links copy. Returns the image path.
    func prepareImage(_ r: D) throws -> String {
        let out = outDir
        if out.isEmpty { throw BDError("No output folder set") }
        if st.set("preset").isEmpty { throw BDError("No PDF preset chosen") }
        if !env.exists(r.s("source")) { throw BDError("Photo no longer exists") }
        env.makeFolders([out])
        guard let a = try? FileManager.default.attributesOfItem(atPath: r.s("source")) else { throw BDError("Photo no longer exists") }
        let mt = ((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        r["_made_sig"] = [(a[.size] as? NSNumber)?.int64Value ?? 0, (mt * 1000).rounded() / 1000, (a[.systemFileNumber] as? NSNumber)?.int64Value ?? 0] as [Any]
        r["_made_hash"] = BDCore.fileHash(r.s("source")) ?? ""
        if r.s("stem").isEmpty || (r.i("rev") == 0 && r.s("pdf").isEmpty && r.s("group").isEmpty) {
            r["stem"] = BDCore.uniqueBase(env, out, BD.splitext(r.s("name")).0)
        }
        let suffix = BDNames.revSuffix(r.i("rev"))
        let oldSuffix = r.i("rev") > 0 ? BDNames.revSuffix(r.i("rev") - 1) : ""
        if r.i("rev") > 0 {
            for k in ["pdf", "indd", "idml"] {
                let p = r.s(k)
                if !p.isEmpty && env.exists(p) && BD.splitext(BD.base(p)).0 != r.s("stem") + suffix {
                    r["versions"] = r.strings("versions") + [p]      // stays beside the new version (alpha.70)
                    r[k] = ""
                }
            }
        }
        var image = r.s("source")
        if st.on("copy_links") {
            let links = BD.join(out, "Links")
            env.makeFolders([links])
            image = BD.join(links, r.s("name"))
            if env.exists(image) && r.i("rev") > 0 {
                if BDCore.fileHash(image) != r.s("_made_hash") {
                    let (stem, ext) = BD.splitext(r.s("name"))
                    let dest = retire(image, stem + oldSuffix + ext)
                    if !dest.isEmpty { r["versions"] = r.strings("versions") + [dest] }
                }
            }
            if !env.exists(image) {
                guard let c = env.copyInto(r.s("source"), folder: links) else { throw BDError("The photo could not be copied into the Links folder") }
                image = c
            }
        }
        let ci = BDNames.captionInfo(r.s("name"), st.settingsCopy())
        r["caption"] = ci["caption"]
        r["caption_note"] = BD.truthy(ci["found"]) || st.set("caption_mode") != "custom" ? "" : "No shot number found in this filename, so the caption is the filename"
        return image
    }

    func finishPhoto(_ r: D) {
        var v = r.v
        if let m = v.removeValue(forKey: "_made_sig") { v["made_sig"] = m }
        if let h = v.removeValue(forKey: "_made_hash") { v["hash"] = h }
        v["sig"] = v["made_sig"] ?? NSNull()
        r.v = v
    }

    /// alpha.70: earlier versions stay in the output folder, so a page made again at a revision whose file is
    /// already there (an Undo, a split) takes the next free one - nothing is ever written over.
    func freeRev(_ base: String, _ rev: Int, current: String) -> Int {
        var n = rev
        while n < rev + 400 {
            let p = BD.join(outDir, base + BDNames.revSuffix(n) + ".pdf")
            if p == current || !env.exists(p) { return n }
            n += 1
        }
        return n
    }

    func buildSingle(_ r: D, _ image: String, place: (String, [String], Bool)? = nil, binderOnly: Bool = false, force: Bool = false) throws {
        let binderMode = st.set("mode") == "binder"
        if !binderOnly && !r.s("stem").isEmpty { r["rev"] = freeRev(r.s("stem"), r.i("rev"), current: r.s("pdf")) }
        let stem = r.s("stem") + BDNames.revSuffix(r.i("rev"))
        var job: J = ["action": "make", "base_template": templatePath, "image": image,
                      "caption": r.s("caption").isEmpty ? BDNames.captionFor(r.s("name"), st.settingsCopy()) : r.s("caption"),
                      "preset": st.set("preset"), "layout": BDState.layout,
                      "pdf": binderOnly ? "" : BD.join(outDir, stem + ".pdf"), "indd": "", "idml": ""]
        if !binderMode && !binderOnly {
            job["indd"] = BD.join(outDir, stem + ".indd")
            if st.on("make_idml") { job["idml"] = BD.join(outDir, stem + ".idml") }
        }
        var b: D? = nil
        if r.i("rev") == 0 && binderMode && r.s("binder").isEmpty {
            D.lock.lock()
            b = currentBinder() ?? newBinder(r.s("stem"))
            D.lock.unlock()
            r["binder"] = b!.s("id")
        } else if !r.s("binder").isEmpty {
            b = findBinder(r.s("binder"))
        }
        let mode = (r.i("rev") > 0 || place != nil) ? "replace" : "add"
        if !binderOnly { r["binder_pending"] = "" }
        if let b = b {
            if b.s("status") == "editing" {
                r["binder_pending"] = mode
                if let p = place { r["_place"] = [p.0, p.1, p.2] as [Any] }
            } else {
                var at = r.s("id"), rm = [r.s("id")], expect = mode == "replace"
                if let p = place { (at, rm, expect) = p } else if let p = r["_place"] as? [Any], p.count == 3 {
                    at = BD.str(p[0]); rm = (p[1] as? [Any] ?? []).map { BD.str($0) }; expect = BD.truthy(p[2])
                }
                job["binder"] = binderTarget(b, r.s("id"), atID: at, removeIDs: rm, expect: expect, force: force)
            }
        }
        let res = try runIndesign(job)
        if !binderOnly { r["pdf"] = job["pdf"]; r["indd"] = job["indd"]; r["idml"] = job["idml"] }
        let o = BD.str(res["orientation"])
        if !o.isEmpty { r["orientation"] = o }
        r["note"] = ""
        if let b = b {
            if !r.s("binder_pending").isEmpty && !binderOnly {
                r["note"] = "Goes into \(b.s("name")) when you resume building"
            } else if BD.truthy(res["binder_error"]) {
                r["binder_pending"] = mode
                noteBinderProblem(r, b, res, r.s("name"))
                if binderOnly && BD.str(res["binder_code"]) == "BUSY" { throw BDError(BD.str(res["binder_error"]), "BUSY") }
            } else {
                r["binder_pending"] = ""
                var v = r.v; v.removeValue(forKey: "_place"); r.v = v
                applyBinderResult(b, res)
                if (r.i("rev") > 0 || place != nil) && b.s("status") == "closed" { try refreshCombined(b, "\(r.s("name")) updated") }
            }
        }
        env.thumbsChanged([r.s("id")])
    }

    /// alpha.73 (user): a new version of a photo that is already on a binder page (same name in the watch
    /// folder): the page keeps its place and whatever was done to it in InDesign - its picture is relinked to
    /// the new version (with Links copies on, the earlier copy went to Links/z_Previous Versions and the new
    /// one has the same name) and that page alone gets a new PDF, with the next _R, _RA ... ending.
    /// While the binder is open for editing it waits for Resume Building. False: the page or its picture
    /// isn't in the binder any more, so the page is made again the usual way.
    func relinkInBinder(_ r: D, _ image: String, oldImages: [String], force: Bool = false) throws -> Bool {
        guard !r.s("binder").isEmpty, let b = findBinder(r.s("binder")), env.exists(b.s("indd")) else { return false }
        let g = findGroup(r.s("group"))
        let pageID = g != nil && !g!.b("gone") ? g!.s("id") : r.s("id")
        guard b.strings("pages").contains(pageID) else { return false }
        if g == nil && !r.s("binder_pending").isEmpty && r.s("binder_pending") != "relink" { return false }
        if b.s("status") == "editing" {
            r["binder_pending"] = "relink"
            r["_old_images"] = oldImages
            r["note"] = "The new version goes into \(b.s("name")) when you resume building"
            return true
        }
        let (pdf, record) = nextPagePDF(b, pageID)
        busy = "Relinking \(r.s("name")) in \(b.s("name"))"
        let res: J
        do {
            res = try runIndesign(["action": "binder_relink", "path": b.s("indd"), "page_id": pageID, "image": image,
                                   "link_name": r.s("name"), "old": oldImages, "pdf": pdf, "preset": st.set("preset"),
                                   "force": force, "close_after": b.s("status") == "closed"])
        } catch let e as BDError where e.code == "BUSY" {
            r["binder_pending"] = "relink"
            r["_old_images"] = oldImages
            r["note"] = "\(b.s("name")) is open in InDesign; the new version goes in when it's closed"
            log("Binder \(b.s("name")) is open in InDesign: \(r.s("name")) is relinked when it's closed", "warn")
            return true
        }
        applyBinderResult(b, res)
        if (BDCore.num(res["relinked"]) ?? 0) < 1 { return false }
        record()
        r["binder_pending"] = ""
        var v = r.v; v.removeValue(forKey: "_old_images"); v.removeValue(forKey: "_place"); r.v = v
        r["note"] = ""
        if let g = g { g["note"] = ""; g["error"] = "" }
        env.thumbsChanged([pageID])
        log("New version of \(r.s("name")) relinked in \(b.s("name")); page PDF made: \(BD.base(pdf))")
        if b.s("status") == "closed" { try refreshCombined(b, "\(r.s("name")) updated") }
        return true
    }

    func doMake(_ r: D) throws {
        // alpha.73: where the photo was linked before (for the relink of a new version)
        let oldImages = r.i("rev") > 0 ? Array(Set([r.s("source"), BD.join(BD.join(outDir, "Links"), r.s("name"))])) : []
        let image = try prepareImage(r)
        if r.i("rev") > 0, try relinkInBinder(r, image, oldImages: oldImages) {
            finishPhoto(r)
            return
        }
        if let g = findGroup(r.s("group")), !g.b("gone") {
            try buildGroup(g, revision: r.i("rev") > 0 && g.s("status") == "done")
            finishPhoto(r)
            return
        }
        let (layout, side) = pageLayoutSetting()
        if layout != "single" && r.i("rev") == 0 && r.s("pdf").isEmpty {
            D.lock.lock()
            var g = fillingGroup(layout, side)
            if g == nil {
                var bid = ""
                if st.set("mode") == "binder" { bid = (currentBinder() ?? newBinder(r.s("stem"))).s("id") }
                g = newGroup(layout, side, bid, [], filling: true)
                st.filling = g!.s("id")
            }
            g!["members"] = g!.strings("members") + [r.s("id")]
            if g!.strings("members").count >= (BDState.capacity[layout] ?? 4) { g!["filling"] = false }
            r["group"] = g!.s("id"); r["binder"] = g!.s("binder")
            D.lock.unlock()
            try buildGroup(g!)
            finishPhoto(r)
            return
        }
        try buildSingle(r, image)
        finishPhoto(r)
    }

    /// Pages made while the binder was open for editing (or busy) go into the binder.
    func doPending(_ b: D, force: Bool = false) throws {
        let recs = st.records.filter { $0.s("binder") == b.s("id") && !$0.s("binder_pending").isEmpty && $0.s("status") == "done" && $0.s("group").isEmpty }
        let gs = st.groups.filter { $0.s("binder") == b.s("id") && !$0.s("binder_pending").isEmpty && !$0.b("gone") }
        let todo = (recs.map { ("r", $0) } + gs.map { ("g", $0) }).sorted { ($0.1.s("added"), $0.1.s("updated")) < ($1.1.s("added"), $1.1.s("updated")) }
        b["pending_work"] = false
        var changedClosed = false
        // alpha.73: new versions that waited for the binder: relinked (made again the usual way if their page is gone)
        for r in st.records where r.s("binder") == b.s("id") && r.s("binder_pending") == "relink" && r.s("status") == "done" {
            if !env.exists(r.s("source")) { r["note"] = "Photo is gone; not updated in the binder"; r["binder_pending"] = ""; continue }
            let olds = (r["_old_images"] as? [Any] ?? []).map { BD.str($0) }
            if try relinkInBinder(r, imagePath(r), oldImages: olds, force: force) { save(); continue }
            r["binder_pending"] = ""
            if let g = findGroup(r.s("group")), !g.b("gone") { try buildGroup(g, revision: !g.s("pdf").isEmpty, force: force) }
            else { r["binder_pending"] = "replace"; try buildSingle(r, imagePath(r), force: force) }
            save()
        }
        for (kind, o) in todo {
            if kind == "g" {
                busy = "Adding page \(o.s("base")) to \(b.s("name"))"
                try buildGroup(o, binderOnly: true, force: force)
                changedClosed = changedClosed || b.s("status") == "closed"
                save()
                continue
            }
            if !env.exists(o.s("source")) { o["note"] = "Photo is gone; not added to the binder"; o["binder_pending"] = ""; continue }
            busy = "Adding \(o.s("name")) to \(b.s("name"))"
            try buildSingle(o, imagePath(o), binderOnly: true, force: force)
            changedClosed = changedClosed || b.s("status") == "closed"
            save()
        }
        if changedClosed { try refreshCombined(b, "pages updated") }
    }

    // MARK: Sequencing: make / split / undo / arrange

    func pagePhotos(_ id: String) -> [D] {
        if let g = findGroup(id) { return groupPhotos(g) }
        if let r = find(id) { return [r] }
        return []
    }

    func opMakeGroup(_ binderID: String, _ itemIDs: [String], _ layout: String, _ side: String) throws -> J {
        guard let cap = BDState.capacity[layout] else { return ["error": "Unknown layout"] }
        var recs: [D] = []
        for pid in itemIDs { for r in pagePhotos(pid) where !recs.contains(where: { $0 === r }) { recs.append(r) } }
        if recs.isEmpty { return ["error": "Select the pages to put together"] }
        if recs.count > cap { return ["error": "A \(layout == "4up" ? "4-up" : "3-up") page holds \(cap) photos; you selected \(recs.count)"] }
        if recs.contains(where: { $0.s("status") != "done" }) { return ["error": "Wait until all the selected pages are finished"] }
        let olds = itemIDs.compactMap { findGroup($0) }
        let g = newGroup(layout, side, binderID, recs.map { $0.s("id") }, anchor: itemIDs[0], remove: itemIDs)
        var madeFrom: [J] = []
        for pid in itemIDs {
            if let o = findGroup(pid) {
                var revs: J = [:]
                for r in groupPhotos(o) { revs[r.s("id")] = r.i("rev") }
                madeFrom.append(["id": pid, "kind": "group", "rev": o.i("rev"), "files": J(), "revs": revs, "filling": o.b("filling")])
            } else if let r = find(pid) {
                madeFrom.append(["id": pid, "kind": "photo", "rev": r.i("rev"), "files": J()])
            }
        }
        for r in recs {
            if r.s("group").isEmpty, let i = madeFrom.firstIndex(where: { BD.str($0["id"]) == r.s("id") }) { madeFrom[i]["files"] = retireOutputs(r) }
            r["group"] = g.s("id")
        }
        for o in olds {
            if let i = madeFrom.firstIndex(where: { BD.str($0["id"]) == o.s("id") }) { madeFrom[i]["files"] = retireOutputs(o) }
            o["gone"] = true; o["status"] = "merged"; o["filling"] = false
            if st.filling == o.s("id") { st.filling = "" }
        }
        g["made_from"] = madeFrom
        if binderID.isEmpty {
            var seq = st.sequence
            if let i = seq.firstIndex(of: itemIDs[0]) { seq[i] = g.s("id") }
            st.sequence = seq.filter { !itemIDs.dropFirst().contains($0) }
        }
        try buildGroup(g)
        return ["ok": true, "id": g.s("id")]
    }

    func opSplitGroup(_ gid: String) throws -> J {
        guard let g = findGroup(gid), !g.b("gone") else { return ["error": "That page is no longer there"] }
        let recs = groupPhotos(g)
        retireOutputs(g)
        g["gone"] = true; g["status"] = "split"; g["filling"] = false
        if st.filling == gid { st.filling = "" }
        var prev = gid, first = true
        for r in recs {
            r["group"] = ""; r["pdf"] = ""; r["indd"] = ""; r["idml"] = ""
            let place: (String, [String], Bool)? = g.s("binder").isEmpty ? nil : (prev, first ? [gid] : [r.s("id")], first)
            try buildSingle(r, imagePath(r), place: place)
            prev = r.s("id"); first = false
        }
        if g.s("binder").isEmpty {
            let seq = st.sequence
            if let i = seq.firstIndex(of: gid) { st.sequence = Array(seq[..<i]) + recs.map { $0.s("id") } + Array(seq[(i + 1)...]) }
        }
        return ["ok": true]
    }

    func opUndoGroup(_ gid: String) throws -> J {
        guard let g = findGroup(gid), !g.b("gone") else { return ["error": "That page is no longer there"] }
        let madeFrom = (g["made_from"] as? [J] ?? []).filter { m in BD.str(m["kind"]) == "group" ? findGroup(BD.str(m["id"])) != nil : find(BD.str(m["id"])) != nil }
        if madeFrom.isEmpty { return try opSplitGroup(gid) }
        retireOutputs(g)
        g["gone"] = true; g["status"] = "undone"; g["filling"] = false
        let b = g.s("binder").isEmpty ? nil : findBinder(g.s("binder"))
        var prev = gid, first = true
        for m in madeFrom {
            let mid = BD.str(m["id"])
            let place: (String, [String], Bool)? = b != nil ? (prev, first ? [gid] : [mid], first) : nil
            if BD.str(m["kind"]) == "photo", let r = find(mid) {
                r["group"] = ""; r["pdf"] = ""; r["indd"] = ""; r["idml"] = ""
                let same = r.i("rev") == (BD.int(m["rev"]) ?? -1) && restoreOutputs(r, m["files"] as? J)
                if !same {
                    retireOutputs(r)
                    try buildSingle(r, imagePath(r), place: place)
                } else if b != nil {
                    try buildSingle(r, imagePath(r), place: place, binderOnly: true)
                } else {
                    env.thumbsChanged([r.s("id")])
                }
            } else if let o = findGroup(mid) {
                o["gone"] = false; o["status"] = "done"
                let photos = o.strings("members").compactMap { find($0) }
                for r in photos { r["group"] = o.s("id") }
                o["pdf"] = ""; o["indd"] = ""; o["idml"] = ""
                let revs = m["revs"] as? J ?? [:]
                let same = o.i("rev") == (BD.int(m["rev"]) ?? -1) && photos.allSatisfy { $0.i("rev") == (BD.int(revs[$0.s("id")]) ?? -1) }
                    && restoreOutputs(o, m["files"] as? J)
                if let p = place { o["anchor"] = p.0; o["remove"] = p.1.filter { $0 != o.s("id") } } else { o["anchor"] = ""; o["remove"] = [String]() }
                if !same {
                    retireOutputs(o)
                    try buildGroup(o, revision: false)
                } else if b != nil {
                    try buildGroup(o, binderOnly: true)
                } else {
                    env.thumbsChanged([o.s("id")])
                }
            }
            prev = mid; first = false
        }
        if b == nil {
            let seq = st.sequence
            if let i = seq.firstIndex(of: gid) { st.sequence = Array(seq[..<i]) + madeFrom.map { BD.str($0["id"]) } + Array(seq[(i + 1)...]) }
        }
        for rid in g.strings("members") {
            if let r = find(rid), r.s("group") == gid {
                r["group"] = ""
                try buildSingle(r, imagePath(r), place: b != nil ? (prev, [r.s("id")], false) : nil)
                prev = rid
            }
        }
        return ["ok": true]
    }

    func opArrangeGroup(_ gid: String, _ slotsIn: [Any]?, _ side: String?) throws -> J {
        guard let g = findGroup(gid), !g.b("gone") else { return ["error": "That page is no longer there"] }
        let cap = BDState.capacity[g.s("layout")] ?? 4
        var slots = Array((slotsIn ?? []).map { BD.str($0) }.prefix(cap))
        slots += [String](repeating: "", count: cap - slots.count)
        let filled = slots.filter { !$0.isEmpty }
        if filled.sorted() != g.strings("members").sorted() || Set(filled).count != filled.count {
            return ["error": "Each photo on the page needs exactly one box"]
        }
        g["slots"] = slots; g["auto"] = false
        if g.s("layout") == "3up", let s = side, ["left", "right"].contains(s) { g["side"] = s }
        try buildGroup(g)
        return ["ok": true]
    }

    func groupAction(_ op: String, _ body: J) -> J {
        if BD.str(body["binder"]) == BDCore.instantID { return instantGroupAction(op, body) }
        taskLock.lock()
        defer { taskLock.unlock(); busy = "" }
        do {
            let bid = BD.str(body["binder"])
            let b = bid.isEmpty ? nil : findBinder(bid)
            if !bid.isEmpty && b == nil { return ["error": "Binder not found"] }
            if let b = b, b.s("status") == "editing" { return ["error": "\(b.s("name")) is open in InDesign for editing; resume building first"] }
            var res: J
            switch op {
            case "make":
                let ids = (body["ids"] as? [Any] ?? []).compactMap { $0 as? String }
                res = try opMakeGroup(bid, ids, BD.str(body["layout"]), BD.truthy(body["side"]) ? BD.str(body["side"]) : "left")
            case "split": res = try opSplitGroup(BD.str(body["id"]))
            case "undo": res = try opUndoGroup(BD.str(body["id"]))
            case "arrange": res = try opArrangeGroup(BD.str(body["id"]), body["slots"] as? [Any], body["side"] as? String)
            default: res = ["error": "Unknown page action"]
            }
            save()
            return res
        } catch let e as BDError {
            save()
            if e.code == "BUSY" { return ["busy": true, "error": "The binder is still open in InDesign."] }
            return ["error": e.message]
        } catch {
            log("\(error)", "error")
            save()
            return ["error": "\(error)"]
        }
    }

    func doCombine(_ id: String) throws {
        guard let c = st.combines.first(where: { $0.s("id") == id }) else { return }
        c["status"] = "working"
        let out = BD.join(outDir, "Combined")
        env.makeFolders([out])
        let stem = BDCore.uniqueBase(env, out, c.s("name"))
        let job: J = ["action": "combine", "files": c.strings("files"), "preset": st.set("preset"),
                      "pdf": BD.join(out, stem + ".pdf"), "indd": BD.join(out, stem + ".indd"),
                      "idml": st.on("make_idml") ? BD.join(out, stem + ".idml") : ""]
        let res = try runIndesign(job, timeout: 3600)
        c["status"] = "done"; c["pdf"] = job["pdf"]; c["indd"] = job["indd"]; c["idml"] = job["idml"]
        c["pages"] = res["pages"] ?? c.strings("files").count
        log("Combined \(c.i("pages")) pages into \(stem)")
        notify("BinderDrop", "Combined document ready: \(stem)")
    }

    // MARK: Worker

    private func worker() {
        while true {
            qSem.wait()
            qLock.lock()
            let t = queue.isEmpty ? nil : queue.removeFirst()
            qLock.unlock()
            guard let (kind, id) = t else { continue }
            taskLock.lock()
            runTask(kind, id)
            taskLock.unlock()
        }
    }

    /// Runs every queued task now, on this thread (the self-test).
    func drain() {
        while true {
            qLock.lock()
            let t = queue.isEmpty ? nil : queue.removeFirst()
            qLock.unlock()
            guard let (kind, id) = t else { return }
            _ = qSem.wait(timeout: .now())
            taskLock.lock(); runTask(kind, id); taskLock.unlock()
        }
    }

    func runTask(_ kind: String, _ id: String) {
        defer { busy = ""; save() }
        if kind == "make" {
            guard let r = find(id), r.s("status") == "queued" else { return }
            r["status"] = "working"
            busy = r.s("name") + BDNames.revSuffix(r.i("rev"))
            save()
            do {
                try doMake(r)
                r["status"] = "done"; r["error"] = ""
                let g = findGroup(r.s("group"))
                let out = BD.base(g != nil ? g!.s("pdf") : r.s("pdf"))
                log("Done: \(out) (\(r.s("orientation").isEmpty ? "page" : r.s("orientation")))")
                notify("BinderDrop", "Page ready: \(out)")
            } catch {
                r["status"] = "failed"; r["error"] = (error as? BDError)?.message ?? "\(error)"
                log("Failed: \(r.s("name")) - \(r.s("error"))", "error")
                env.log("W-BDROP-2 a page could not be made", warn: true)
            }
        } else if kind == "pending" {
            if let b = findBinder(id), b.s("status") != "editing" {
                do { try doPending(b) } catch {
                    b["pending_work"] = true; b["error"] = (error as? BDError)?.message ?? "\(error)"
                    log("Binder \(b.s("name")): \(b.s("error"))", "warn")
                }
            }
        } else if kind == "combine" {
            busy = "Combining"
            do { try doCombine(id) } catch {
                for c in st.combines where c.s("id") == id { c["status"] = "failed"; c["error"] = (error as? BDError)?.message ?? "\(error)" }
                log("Combine failed: \((error as? BDError)?.message ?? "\(error)")", "error")
            }
        }
    }
}

/// A value shared between threads.
final class BDBox<T> {
    private let lock = NSLock()
    private var v: T
    init(_ value: T) { v = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
