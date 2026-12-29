// IngestManager.swift  (PhotoLab, Photo Mechanic's ingest model)
// Every ingest is a job: one card (or folder) to its destination(s). Several cards run at once, each on
// its own queue. Cards started while others are still running belong to the same session: they share
// the run number ({seqn} in folder names, so they land in the same folder) and one shot counter
// ({seqn} in file names, no number used twice). A card inserted with Auto-ingest on starts by itself.
// The jobs and the finished ones (kept between launches until you clear them) are shown in the Ingest
// Status panel (IngestStatusWindow).

import AppKit

final class IngestJob {
    enum State { case waiting, scanning, reading, copying, done, stopped, failed }
    let id = UUID()
    let source: String
    let settings: IngestSettings
    let title: String
    var state = State.waiting
    var progress = 0.0
    var current = ""
    var detail = ""
    var notes: [String] = []
    var folder = ""
    let started = Date()
    var finished: Date?
    var engine: IngestEngine?
    var stopRequested = false
    var ok = false

    init(source: String, settings: IngestSettings) {
        self.source = source
        self.settings = settings
        let card = Paths.lastComponent(source) == "DCIM" ? Paths.lastComponent(Paths.parent(source)) : Paths.lastComponent(source)
        title = card + " \u{2192} " + Paths.lastComponent(settings.destination)
    }

    var active: Bool { return finished == nil }
}

/// A finished ingest, as kept in the status panel.
struct IngestRecord {
    var title: String
    var date: Date
    var detail: String
    var notes: [String]
    var folder: String
    var ok: Bool

    var dict: [String: Any] {
        return ["title": title, "date": date.timeIntervalSince1970, "detail": detail, "notes": notes, "folder": folder, "ok": ok]
    }

    init(title: String, date: Date, detail: String, notes: [String], folder: String, ok: Bool) {
        (self.title, self.date, self.detail, self.notes, self.folder, self.ok) = (title, date, detail, notes, folder, ok)
    }

    init?(_ d: [String: Any]) {
        guard let t = d["title"] as? String else { return nil }
        self.init(title: t, date: Date(timeIntervalSince1970: d["date"] as? Double ?? 0), detail: d["detail"] as? String ?? "",
                  notes: d["notes"] as? [String] ?? [], folder: d["folder"] as? String ?? "", ok: d["ok"] as? Bool ?? false)
    }
}

final class IngestManager {
    static let shared = IngestManager()
    static let changed = Notification.Name("PhotoLabIngestChanged")

    private(set) var jobs: [IngestJob] = []
    private(set) var history: [IngestRecord] = []
    let journal = IngestJournal(files: App.files)
    private let d = UserDefaults.standard
    // The session's numbers (main thread, except nextShot which locks).
    private var sessionRun: (value: Int, width: Int)?
    private var sessionCopied = false
    private var sessionFolderSeq = false
    private let shotLock = NSLock()
    private var shotNext = 1, shotWidth = 0

    init() {
        history = (d.array(forKey: "ingest.history") as? [[String: Any]] ?? []).compactMap { IngestRecord($0) }
    }

    private func post() { NotificationCenter.default.post(name: IngestManager.changed, object: self) }

    // MARK: Settings as a form (the Ingest window, presets, auto-ingest)

    /// The keys an ingest preset holds (not the counters: those go on from ingest to ingest).
    static let formKeys = ["dest", "second", "secondOn", "folder", "folderOn", "rename", "renameOn", "skip", "pictures",
                           "eject", "erase", "meta"]

    /// The Ingest window's settings as they are now.
    var currentForm: [String: Any] {
        var f: [String: Any] = [:]
        for k in IngestManager.formKeys { if let v = d.object(forKey: "ingest." + k) { f[k] = v } }
        return f
    }

    var presetNames: [String] {
        return (d.dictionary(forKey: "ingest.presets") ?? [:]).keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func preset(_ name: String) -> [String: Any]? {
        return (d.dictionary(forKey: "ingest.presets") ?? [:])[name] as? [String: Any]
    }

    func savePreset(_ name: String, _ form: [String: Any]) {
        var all = d.dictionary(forKey: "ingest.presets") ?? [:]
        all[name] = form
        d.set(all, forKey: "ingest.presets")
    }

    func deletePreset(_ name: String) {
        var all = d.dictionary(forKey: "ingest.presets") ?? [:]
        all.removeValue(forKey: name)
        d.set(all, forKey: "ingest.presets")
    }

    /// Settings for one source from a form (the counters are the session's).
    static func settings(_ f: [String: Any], source: String) -> IngestSettings {
        func str(_ k: String) -> String { return (f[k] as? String ?? "").trimmingCharacters(in: .whitespaces) }
        func on(_ k: String, _ def: Bool = false) -> Bool { return f[k] as? Bool ?? def }
        var s = IngestSettings()
        s.source = source
        s.destination = str("dest")
        s.secondDestination = on("secondOn") ? str("second") : ""
        s.folderTemplate = on("folderOn", true) ? (f["folder"] as? String ?? "") : ""
        s.renameTemplate = on("renameOn") ? (f["rename"] as? String ?? "") : ""
        s.runSeqText = UserDefaults.standard.string(forKey: "ingest.runSeq") ?? "001"
        s.shotSeqText = UserDefaults.standard.string(forKey: "ingest.shotSeq") ?? "0001"
        s.skipIngested = on("skip", true)
        s.onlyPictures = on("pictures")
        s.eject = on("eject")
        s.eraseCard = on("erase")
        let meta = f["meta"] as? String ?? ""
        if !meta.isEmpty {
            let t = TemplateSnapshot.load(preset: meta == IngestManager.templateName ? nil : meta)
            s.template = IngestSettings.TemplateValues(values: t.values, ticked: t.ticked, modes: t.modes, rating: t.rating)
        }
        return s
    }

    static let templateName = "Metadata Template (Cmd-I)"

    /// Why these settings can't run ("" = they can).
    static func problem(_ s: IngestSettings) -> String {
        var isDir: ObjCBool = false
        if s.destination.isEmpty || !FileManager.default.fileExists(atPath: s.destination, isDirectory: &isDir) || !isDir.boolValue {
            return "Choose where the pictures go (an existing folder)."
        }
        if !s.secondDestination.isEmpty && !(FileManager.default.fileExists(atPath: s.secondDestination, isDirectory: &isDir) && isDir.boolValue) {
            return "The backup place is not an existing folder."
        }
        for dst in [s.destination, s.secondDestination] where !dst.isEmpty {
            if (dst + "/").hasPrefix(s.source + "/") { return "The destination is inside the source." }
        }
        return ""
    }

    // MARK: Jobs

    /// Start one job per source. Returns a problem to show, or "".
    @discardableResult
    func start(sources: [String], form: [String: Any]) -> String {
        var started = 0
        for src in sources {
            if jobs.contains(where: { $0.active && $0.source == src }) { continue }
            let s = IngestManager.settings(form, source: src)
            let p = IngestManager.problem(s)
            if !p.isEmpty { return p }
            let job = IngestJob(source: src, settings: s)
            if !jobs.contains(where: { $0.active }) {
                // A new session: the numbers from the settings.
                sessionRun = IngestPlan.seq(s.runSeqText)
                sessionCopied = false
                sessionFolderSeq = false
                let sh = IngestPlan.seq(s.shotSeqText)
                shotLock.lock(); shotNext = sh.value; shotWidth = sh.width; shotLock.unlock()
            }
            if s.folderTemplate.contains("{") { sessionFolderSeq = true }
            jobs.insert(job, at: 0)
            run(job)
            started += 1
        }
        if started > 0 { IngestStatusWindow.show() }
        post()
        return ""
    }

    private func nextShot() -> Int {
        shotLock.lock(); defer { shotLock.unlock() }
        let n = shotNext
        shotNext += 1
        // Kept as it goes: a crash or a quit does not hand the same numbers out again.
        let text = IngestPlan.format(shotNext, shotWidth)
        DispatchQueue.main.async { UserDefaults.standard.set(text, forKey: "ingest.shotSeq") }
        return n
    }

    private func update(_ job: IngestJob, _ body: @escaping (IngestJob) -> Void) {
        DispatchQueue.main.async {
            body(job)
            NotificationCenter.default.post(name: IngestManager.changed, object: job)
        }
    }

    private func run(_ job: IngestJob) {
        let s = job.settings
        let runSeq = sessionRun ?? IngestPlan.seq(s.runSeqText)
        let card = IngestWindow.cardID(job.source)
        App.log.info("INGEST START \(job.source) -> \(s.destination)" + (s.secondDestination.isEmpty ? "" : " + \(s.secondDestination)"))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let m = self else { return }
            m.update(job) { $0.state = .scanning; $0.detail = "Looking at the card\u{2026}" }
            let shots = IngestPlan.shots(IngestEngine.scan(job.source), onlyPictures: s.onlyPictures)
            if job.stopRequested { m.finish(job, nil); return }
            m.update(job) { $0.state = .reading; $0.detail = "Reading the details of \(shots.count) shot(s)\u{2026}" }
            var texts = [s.folderTemplate, s.renameTemplate]
            if let t = s.template { texts += Array(t.values.values) }
            let todo = s.skipIngested ? shots.filter { sh in !sh.files.allSatisfyCompat { m.journal.isDone(card, $0) } } : shots
            let recs = TemplateReads.records(todo.map { $0.primary.path }.filter { PhotoFormats.isImage(Paths.lastComponent($0)) }, texts: texts)
            if job.stopRequested { m.finish(job, nil); return }
            let e = IngestEngine(settings: s, ops: App.ops, journal: m.journal)
            DispatchQueue.main.async { job.engine = e; if job.stopRequested { e.cancel() } }
            e.onLog = { l in m.update(job) { $0.notes.append(l) } }
            // Review #26 (alpha.123): the template goes through the one metadata queue, like every other write.
            e.writeMetadata = { items in BackgroundMetaWriter.shared.queue.sync { App.ops.writeMetadata(items) } }
            var last = Date.distantPast
            e.onProgress = { done, total, bd, bt, cur in
                // At most 5 updates a second.
                let now = Date()
                if now.timeIntervalSince(last) < 0.2 && done < total { return }
                last = now
                m.update(job) {
                    $0.state = .copying
                    $0.progress = bt > 0 ? Double(bd) / Double(bt) : (total > 0 ? Double(done) / Double(total) : 1)
                    $0.detail = cur.isEmpty ? "Finishing\u{2026}" : "\(min(done + 1, total)) of \(total) shots: \(cur)"
                }
            }
            // alpha.61: "new files here" for the Goodbye Drill and the lab network, at most every 2 s.
            var landedDirs = Set<String>()
            var lastNotice = Date.distantPast
            func notice(force: Bool) {
                guard !landedDirs.isEmpty, force || Date().timeIntervalSince(lastNotice) >= 2 else { return }
                let f = Array(landedDirs)
                landedDirs = []
                lastNotice = Date()
                DispatchQueue.main.async { NotificationCenter.default.post(name: .photoLabNewFiles, object: nil, userInfo: ["folders": f]) }
            }
            e.onLanded = { dirs in landedDirs.formUnion(dirs); notice(force: false) }
            let r = e.run(shots: shots, cardID: card, records: recs, runSeq: runSeq, allocateShot: { m.nextShot() })
            notice(force: true)
            var r2 = r
            // Eject last (after an erase), only when everything was copied.
            if s.eject {
                if r.failures.isEmpty && !r.cancelled && r.notCopied == 0 {
                    let root = (try? URL(fileURLWithPath: s.source).resourceValues(forKeys: [.volumeURLKey]))?.volume ?? URL(fileURLWithPath: s.source)
                    FileReads.letGo(under: root.path)       // alpha.174
                    do {
                        try NSWorkspace.shared.unmountAndEjectDevice(at: root)
                        r2.failures = []
                        r2.eraseNote += (r2.eraseNote.isEmpty ? "" : " ") + "The card was ejected."
                    } catch {
                        r2.eraseNote += (r2.eraseNote.isEmpty ? "" : " ") + "The card could not be ejected (\(error.localizedDescription)): eject it in the Finder."
                    }
                } else {
                    r2.eraseNote += (r2.eraseNote.isEmpty ? "" : " ") + "The card was not ejected: not everything was copied."
                }
            }
            m.finish(job, r2)
        }
    }

    private func finish(_ job: IngestJob, _ r: IngestEngine.Result?) {
        DispatchQueue.main.async {
            job.finished = Date()
            job.engine = nil
            job.progress = 1
            if let r = r {
                job.folder = r.firstFolder
                for f in r.failures { job.notes.append("NOT DONE " + f) }
                job.ok = r.failures.isEmpty && !r.cancelled && r.notCopied == 0
                job.state = r.cancelled ? .stopped : (job.ok ? .done : .failed)
                job.detail = (r.cancelled ? "Stopped. " : "") + "\(r.copied) shot(s) copied and checked"
                    + (r.skipped > 0 ? ", \(r.skipped) ingested before" : "")
                    + (r.notCopied > 0 ? ", \(r.notCopied) NOT copied" : "")
                    + (r.failures.isEmpty ? "." : ", \(r.failures.count) problem(s).")
                if !r.eraseNote.isEmpty { job.notes.append(r.eraseNote) }
                if !job.ok && !job.settings.eraseCard { job.notes.append("Nothing on the card was changed.") }
                if r.copied > 0 { self.sessionCopied = true }
            } else {
                job.state = .stopped
                job.detail = "Stopped before anything was copied. Nothing on the card was changed."
            }
            App.log.info("INGEST END \(job.source): \(job.detail)")
            self.history.insert(IngestRecord(title: job.title, date: job.finished ?? Date(), detail: job.detail,
                                             notes: Array(job.notes.suffix(40)), folder: job.folder, ok: job.ok), at: 0)
            if self.history.count > 100 { self.history = Array(self.history.prefix(100)) }
            self.saveHistory()
            self.jobs.removeAll { $0 === job }
            if !self.jobs.contains(where: { $0.active }) {
                // The session is over: the next run number for next time.
                if self.sessionCopied && self.sessionFolderSeq, let run = self.sessionRun {
                    UserDefaults.standard.set(IngestPlan.format(run.value + 1, run.width), forKey: "ingest.runSeq")
                }
                self.sessionRun = nil
            }
            self.post()
            if job.state == .done { NSSound(named: "Glass")?.play() } else { NSSound.beep() }
        }
    }

    func stop(_ id: UUID) {
        guard let j = jobs.first(where: { $0.id == id }), j.active else { return }
        j.stopRequested = true
        j.engine?.cancel()
        j.detail = "Stopping after the file being copied\u{2026}"
        post()
    }

    func clearHistory() {
        history = []
        saveHistory()
        post()
    }

    private func saveHistory() { d.set(history.map { $0.dict }, forKey: "ingest.history") }

    // MARK: Auto-ingest

    private var watching = false

    func startWatching() {
        guard !watching else { return }
        watching = true
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(mounted(_:)), name: NSWorkspace.didMountNotification, object: nil)
    }

    @objc private func mounted(_ n: Notification) {
        guard d.bool(forKey: "ingest.auto") else { return }
        guard let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        let root = url.path
        // The card's folders may take a moment to be readable.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let m = self, IngestWindow.cards().contains(root) else { return }
            let presetName = m.d.string(forKey: "ingest.autoPreset") ?? ""
            let form = presetName.isEmpty ? m.currentForm : (m.preset(presetName) ?? m.currentForm)
            let src = IngestWindow.dcim(root)
            App.log.info("INGEST AUTO \(root) preset=\(presetName.isEmpty ? "(current settings)" : presetName)")
            let p = m.start(sources: [src], form: form)
            if !p.isEmpty {
                m.history.insert(IngestRecord(title: Paths.lastComponent(root), date: Date(), detail: "Auto-ingest did not start: " + p,
                                              notes: ["Nothing on the card was changed."], folder: "", ok: false), at: 0)
                m.saveHistory()
                m.post()
                IngestStatusWindow.show()
            }
        }
    }
}
