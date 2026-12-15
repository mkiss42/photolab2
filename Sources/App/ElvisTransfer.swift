// ElvisTransfer.swift
// 1.0.0-alpha.141 (user, Decision Log 2026-12-08 "Elvis transfers"): downloads from Elvis and uploads to it,
// new Elvis folders and collections, adding to a collection. Never frictionless: every one is planned first
// (Core/ElvisTransferPlan.swift), shown in a dialog that says what will happen - and what will not - with
// Cancel as the default button, and only then done, one job at a time, in the Transfers tool (Elvis Tools).
// Files on the drive change only through FileOperations (a download's checked copy into place; a sidecar
// embedded into its RAW before an upload). Elvis is changed only through ElvisClient's create, createFolder
// and createRelation - nothing in Elvis is ever replaced, moved, renamed or removed from here.
//
// Ways in: drag Elvis assets onto a folder (in a pane, the list or the Contact Sheet) = download; drag files or
// folders (from a pane or Finder) onto an Elvis folder = upload; drag Elvis assets onto a collection = add to
// it; File > Download from Elvis... (any folder, chosen), File > New Folder (in Elvis), File > New Elvis
// Collection...

import AppKit

// MARK: - Dragging Elvis assets

enum ElvisDrag {
    static let type = NSPasteboard.PasteboardType("com.photolab.elvis-asset")

    /// What an Elvis asset puts on a drag (its PhotoLab path); nil for anything else (folders, collections).
    static func writer(_ path: String) -> NSPasteboardItem? {
        guard ElvisCatalog.isElvis(path), ElvisCatalog.shared.ref(path)?.kind == .asset else { return nil }
        let i = NSPasteboardItem()
        i.setString(path, forType: type)
        return i
    }

    static func read(_ pb: NSPasteboard) -> [String]? {
        let l = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: type) }.filter { ElvisCatalog.isElvis($0) }
        return l.isEmpty ? nil : l
    }

    static func isCollection(_ path: String) -> Bool {
        guard ElvisCatalog.isElvis(path) else { return false }
        if let r = ElvisCatalog.shared.ref(path) { return r.kind == .collection }
        return ElvisCatalog.elvisPath(path).lowercased().hasSuffix(".collection")
    }

    /// An Elvis folder files can be uploaded into (not the top, not a collection, not an asset).
    static func canUploadInto(_ dest: String) -> Bool {
        guard ElvisCatalog.isElvis(dest), dest != ElvisCatalog.root, !isCollection(dest) else { return false }
        if let r = ElvisCatalog.shared.ref(dest), r.kind != .folder { return false }
        return !ElvisCatalog.isMoreEntry(dest)
    }
}

// MARK: - Jobs (shown in the Transfers tool)

final class ElvisJob {
    struct State {
        var status = "Getting ready\u{2026}"
        var done = 0
        var total = 0
        var bytes: Int64 = 0
        var totalBytes: Int64 = 0
        var finished = false
        var problems: [String] = []
        /// alpha.143: what was skipped on purpose (already in Elvis, came from Elvis) - not problems.
        var notes: [String] = []
    }
    let title: String
    let stop = AtomicFlag()
    /// alpha.146 (user): an upload's pace - milliseconds between files, and bytes a second (0: none). No limit at first.
    let pauseMs = AtomicFlag()
    let bytesPerSecond = AtomicFlag()
    var isUpload = false
    private let lock = NSLock()
    private var s = State()

    init(_ title: String) { self.title = title }

    /// alpha.171 (user): an upload starts with the last upload's pace when Settings > Elvis says so.
    func startWithKeptPace() {
        guard Elvis.keepUploadPace else { return }
        pauseMs.value = max(0, min(600_000, Elvis.lastUploadPauseMs))
        bytesPerSecond.value = max(0, Elvis.lastUploadBytesPerSecond)
        if pauseMs.value > 0 || bytesPerSecond.value > 0 {
            Log.shared?.info("Elvis upload pace kept from the last upload: \(pauseMs.value) ms between files, " +
                (bytesPerSecond.value > 0 ? String(format: "%.1f Mbps", Double(bytesPerSecond.value) * 8 / 1_000_000) : "no speed limit"))
        }
    }

    var state: State { lock.lock(); defer { lock.unlock() }; return s }
    var stopped: Bool { return stop.value != 0 }

    func change(_ f: (inout State) -> Void) {
        lock.lock(); f(&s); lock.unlock()
        ElvisJobs.shared.poke()
    }
}

final class ElvisJobs {
    static let shared = ElvisJobs()
    static let changed = Notification.Name("PhotoLabElvisJobsChanged")
    private(set) var jobs: [ElvisJob] = []          // main thread
    private let lock = NSLock()
    private var poked = false

    func add(_ j: ElvisJob) {
        jobs.insert(j, at: 0)
        var finished = jobs.filter { $0.state.finished }
        while jobs.count > 12, let old = finished.popLast() { jobs.removeAll { $0 === old } }
        NotificationCenter.default.post(name: ElvisJobs.changed, object: nil)
    }

    func clearFinished() {
        jobs.removeAll { $0.state.finished }
        NotificationCenter.default.post(name: ElvisJobs.changed, object: nil)
    }

    /// From any thread: the tool is told at most 4 times a second.
    func poke() {
        lock.lock()
        if poked { lock.unlock(); return }
        poked = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            self.lock.lock(); self.poked = false; self.lock.unlock()
            NotificationCenter.default.post(name: ElvisJobs.changed, object: nil)
        }
    }
}

// MARK: - Transfers

enum ElvisTransfer {
    /// One transfer at a time (gentle on Elvis and on the share).
    static let queue = DispatchQueue(label: "photolab.elvis.transfers", qos: .userInitiated)

    static func message(_ e: Error) -> String {
        if let x = e as? ElvisError { return x.message }
        if let x = e as? LocalizedError, let d = x.errorDescription { return d }
        return "\(e)"
    }

    private static func size(_ b: Int64) -> String { return ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    private static func n(_ k: Int, _ word: String) -> String { return "\(ElvisCatalog.number(k)) \(word)\(k == 1 ? "" : "s")" }
    private static func names(_ l: [String], _ most: Int = 4) -> String {
        let shown = l.prefix(most).map { Paths.lastComponent($0) }.joined(separator: ", ")
        return l.count > most ? shown + " \u{2026} (+\(l.count - most))" : shown
    }

    /// The confirmation every transfer goes through. Cancel is the default button (Return cancels); the
    /// action needs its own click. Returns the options' states, or nil when cancelled.
    static func confirm(_ title: String, _ lines: [String], go: String, options: [(String, Bool)] = [], window: NSWindow?) -> [Bool]? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = lines.map { "\u{2022} " + $0 }.joined(separator: "\n")
        a.addButton(withTitle: "Cancel")
        let goButton = a.addButton(withTitle: go)
        goButton.keyEquivalent = ""
        var checks: [NSButton] = []
        if !options.isEmpty {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            for (t, on) in options {
                let b = NSButton(checkboxWithTitle: t, target: nil, action: nil)
                b.state = on ? .on : .off
                checks.append(b)
                stack.addArrangedSubview(b)
            }
            stack.frame = NSRect(x: 0, y: 0, width: 420, height: CGFloat(options.count) * 24)
            a.accessoryView = stack
        }
        guard a.runModal() == .alertSecondButtonReturn else { return nil }
        return checks.map { $0.state == .on }
    }

    static func tell(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    private static func start(_ job: ElvisJob, from pane: BrowserPane?) {
        ElvisJobs.shared.add(job)
        ElvisTools.showTransfers(near: pane)
    }

    private static func finish(_ job: ElvisJob, _ summary: String) {
        job.change { st in
            st.finished = true
            st.status = (job.stopped ? "Stopped. " : "") + summary + (st.problems.isEmpty ? "" : " \u{2013} \(n(st.problems.count, "problem"))")
        }
        DispatchQueue.main.async { Elvis.reloadPanes() }
        Log.shared?.info("Elvis transfer: \(job.title): \(job.state.status)")
    }

    // MARK: Download

    /// File > Download from Elvis...: the selection, into a folder chosen here.
    static func downloadChoosingFolder(from pane: BrowserPane) {
        let sel = pane.list.selectedRowEntries().map { $0.path }.filter { ElvisCatalog.shared.ref($0)?.kind == .asset }
        guard !sel.isEmpty else { tell("Select Elvis assets first", "Download from Elvis takes the assets selected in this pane (not folders or collections)."); return }
        guard let dir = FolderChooser.choose(title: "Download from Elvis", prompt: "Download Here", start: nil,
                                             message: "The folder the \(n(sel.count, "original")) go into. Files in it are never replaced.") else { return }
        download(sel, into: dir, from: pane)
    }

    static func download(_ paths: [String], into dir: String, from pane: BrowserPane?) {
        guard !VirtualPlaces.isVirtual(dir) else { NSSound.beep(); return }
        let cat = ElvisCatalog.shared
        guard !cat.archivedField.isEmpty else {
            tell("Downloads need the archived flag field", "Set it in Settings > Elvis. PhotoLab asks it before every download, so that it never makes Elvis fetch a file from tape.")
            return
        }
        Elvis.whenLoggedIn { ok in
            guard ok else { return }
            Elvis.queue.async {
                let got = cat.downloadSources(paths)
                let existing = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).map { $0.lowercased() })
                let free = (try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map { Int64($0) }
                let plan = ElvisDownloadPlan.make(got.sources, existingNames: existing)
                DispatchQueue.main.async { confirmDownload(plan, into: dir, free: free, error: got.error, from: pane) }
            }
        }
    }

    private static func confirmDownload(_ plan: ElvisDownloadPlan, into dir: String, free: Int64?, error: String?, from pane: BrowserPane?) {
        let folder = Paths.lastComponent(dir)
        // alpha.150: archived ones can be restored and downloaded when back - only if ticked (every restore is deliberate)
        let canRestore = !plan.archived.isEmpty && Elvis.archiveService().service != nil
        if plan.items.isEmpty && plan.taken.isEmpty && !canRestore {
            var why: [String] = []
            if !plan.archived.isEmpty { why.append("\(n(plan.archived.count, "asset")) archived (on tape): this asset is archived - you need to restore it first.") }
            if plan.notAssets > 0 { why.append("Folders and collections can't be downloaded: select their assets.") }
            if let e = error { why.append(e) }
            tell("Nothing to download", why.isEmpty ? "Select Elvis assets." : why.joined(separator: "\n"))
            return
        }
        var lines = ["Into \u{201C}\(folder)\u{201D} (\(dir)). Files already in it are never replaced.",
                     "Elvis keeps everything as it is."]
        if !plan.archived.isEmpty {
            lines.append("\(n(plan.archived.count, "asset")) archived (on tape) will not be downloaded now: \(names(plan.archived.map { $0.name }))."
                         + (canRestore ? " Tick below to have them restored from tape and downloaded here when they are back (it can take hours; a restore can't be stopped)."
                                       : " Restore them first (LTO tool)."))
        }
        if plan.notAssets > 0 { lines.append("\(n(plan.notAssets, "folder or collection")) left out: only assets download.") }
        if !plan.taken.isEmpty { lines.append("\(n(plan.taken.count, "name")) already in the folder: \(names(plan.taken.map { $0.name })).") }
        if let e = error { lines.append("Elvis didn't answer for some: \(e)") }
        let total = plan.totalBytes + plan.taken.reduce(Int64(0)) { $0 + $1.size }
        if let f = free, total > f {
            tell("Not enough free space", "The download needs \(size(total)); \u{201C}\(folder)\u{201D} has \(size(f)) free. Nothing was downloaded.")
            return
        }
        var opts: [(String, Bool)] = []
        if !plan.taken.isEmpty { opts.append(("Download those \(plan.taken.count) too, with a number (\u{201C}name 2.jpg\u{201D})", false)) }
        if canRestore { opts.append(("Restore the \(plan.archived.count) archived from tape and download them here when they are back", false)) }
        let onlyArchived = plan.items.isEmpty && plan.taken.isEmpty
        guard let chosen = confirm(onlyArchived ? "Download \(n(plan.archived.count, "archived asset")) when restored from tape?"
                                                : "Download \(n(plan.items.count, "original")) (\(size(plan.totalBytes))) from Elvis?", lines,
                                   go: "Download", options: opts, window: pane?.view.window) else { return }
        let takenToo = !plan.taken.isEmpty && chosen.first == true
        let restoreToo = canRestore && chosen.last == true
        if restoreToo {
            let arch = plan.archived
            ElvisRestore.request(arch.map { $0.id }, names: arch.map { $0.name }, window: pane?.view.window) { problem in
                if problem == nil { RestoreDownloads.shared.add(arch, into: dir); ElvisTools.showTransfers(near: pane) }
            }
        }
        let items = plan.items + (takenToo ? plan.taken : [])
        guard !items.isEmpty else { return }
        let job = ElvisJob("Download \(n(items.count, "original")) to \(folder)")
        job.change { $0.total = items.count; $0.totalBytes = items.reduce(Int64(0)) { $0 + $1.size }; $0.status = "Waiting for the transfer before it" }
        start(job, from: pane)
        let field = ElvisCatalog.shared.archivedField
        queue.async {
            guard let c = ElvisCatalog.shared.client else { job.change { $0.problems.append("Not logged in to Elvis.") }; finish(job, "Nothing downloaded."); return }
            var base: Int64 = 0
            var got = 0
            for s in items {
                if job.stopped { break }
                job.change { $0.status = "Downloading \(s.name)" }
                do {
                    _ = try c.downloadOriginal(id: s.id, archivedField: field, progress: { b in job.change { $0.bytes = base + b } },
                                               isCancelled: { job.stopped }, deliver: { file, name, sz in
                                                   try App.ops.receiveDownload(file, into: dir, name: name, expectedSize: sz)
                                               })
                    got += 1
                } catch {
                    let m = message(error)
                    if !job.stopped { job.change { $0.problems.append("\(s.name): \(m)") } }
                    if let e = error as? ElvisError, e.kind == .notLoggedIn { break }
                }
                base += s.size
                job.change { $0.done += 1; $0.bytes = base }
            }
            finish(job, "\(n(got, "original")) downloaded into \(folder).")
        }
    }

    // MARK: Upload

    private static func localChildren(_ dir: String) -> [ElvisUploadPlan.Node]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        return names.compactMap { n in
            var e: Int32 = 0
            guard let i = Sys.lstatInfo(Paths.join(dir, n), &e) else { return nil }
            return ElvisUploadPlan.Node(name: n, isDir: i.isDirectory, isLink: i.isSymlink, size: i.size, modified: i.modified)
        }
    }

    /// alpha.143 (user): getting ready only looks at the files on the drive (a folder of 9,000 files took long when
    /// every file was also read for its Elvis ID and asked of Elvis first). The checks with Elvis and the sidecar
    /// comparisons happen as the upload goes, 50 files at a time; RAWs whose sidecar must be embedded first are
    /// embedded beside the upload while the other files go up.
    static func upload(_ sources: [String], into dropped: String, from pane: BrowserPane) {
        // alpha.154 (user): dropped on a collection - up into the collection's folder, then added to the collection
        let onCollection = ElvisDrag.isCollection(dropped)
        let collection: ElvisRef? = onCollection ? ElvisCatalog.shared.ref(dropped) : nil
        if onCollection && (collection?.kind != .collection || collection?.id.isEmpty != false) { NSSound.beep(); return }
        let dest = onCollection ? Paths.parent(dropped) : dropped
        guard ElvisDrag.canUploadInto(dest), !sources.isEmpty, !sources.contains(where: { VirtualPlaces.isVirtual($0) }) else { NSSound.beep(); return }
        let elvisDir = ElvisCatalog.elvisPath(dest)
        Elvis.whenLoggedIn { ok in
            guard ok else { return }
            let job = ElvisJob(collection == nil ? "Upload to \(ElvisCatalog.shared.displayPath(dest))"
                               : "Upload to \(ElvisCatalog.shared.displayPath(dest)) + \(ElvisCatalog.shared.title(dropped))")
            job.isUpload = true
            job.startWithKeptPace()
            job.change { $0.status = "Getting ready: looking at \(n(sources.count, "item")) on the drive" }
            start(job, from: pane)
            Elvis.queue.async {
                let dragged: [(path: String, node: ElvisUploadPlan.Node)] = sources.compactMap { p in
                    var e: Int32 = 0
                    guard let i = Sys.lstatInfo(p, &e) else { return nil }
                    return (path: p, node: ElvisUploadPlan.Node(name: Paths.lastComponent(p), isDir: i.isDirectory, isLink: i.isSymlink, size: i.size, modified: i.modified))
                }
                let plan = ElvisUploadPlan.make(dragged: dragged, into: elvisDir, children: localChildren, sidecarFor: { Sidecars.find(for: $0) })
                DispatchQueue.main.async {
                    if job.stopped { finish(job, "Nothing uploaded."); return }
                    confirmUpload(job, plan, dest: dest, collection: collection.map { (id: $0.id, name: ElvisCatalog.shared.title(dropped)) }, from: pane)
                }
            }
        }
    }

    /// alpha.155 (user: Compare Trees' first action): what is only on the drive, uploaded into the matching Elvis
    /// folders - one plan, one question, one job (as a drag would, folder by folder).
    static func uploadMissing(_ groups: [(sources: [String], dest: String)], root: String, from pane: BrowserPane) {
        let ok = groups.filter { !$0.sources.isEmpty && ElvisDrag.canUploadInto($0.dest) && !$0.sources.contains(where: { VirtualPlaces.isVirtual($0) }) }
        guard !ok.isEmpty else { tell("Nothing to upload here", "The missing items' Elvis folders can't take uploads (the top of Elvis or a collection)."); return }
        Elvis.whenLoggedIn { loggedIn in
            guard loggedIn else { return }
            let count = ok.reduce(0) { $0 + $1.sources.count }
            let job = ElvisJob("Upload missing to \(ElvisCatalog.shared.displayPath(root))")
            job.isUpload = true
            job.startWithKeptPace()
            job.change { $0.status = "Getting ready: looking at \(n(count, "item")) on the drive" }
            start(job, from: pane)
            Elvis.queue.async {
                let plans: [ElvisUploadPlan] = ok.map { g in
                    let dragged: [(path: String, node: ElvisUploadPlan.Node)] = g.sources.compactMap { p in
                        var e: Int32 = 0
                        guard let i = Sys.lstatInfo(p, &e) else { return nil }
                        return (path: p, node: ElvisUploadPlan.Node(name: Paths.lastComponent(p), isDir: i.isDirectory, isLink: i.isSymlink, size: i.size, modified: i.modified))
                    }
                    return ElvisUploadPlan.make(dragged: dragged, into: ElvisCatalog.elvisPath(g.dest), children: localChildren, sidecarFor: { Sidecars.find(for: $0) })
                }
                let plan = ElvisUploadPlan.merged(plans)
                DispatchQueue.main.async {
                    if job.stopped { finish(job, "Nothing uploaded."); return }
                    confirmUpload(job, plan, dest: root, collection: nil, from: pane)
                }
            }
        }
    }

    private static func confirmUpload(_ job: ElvisJob, _ plan: ElvisUploadPlan, dest: String, collection: (id: String, name: String)?, from pane: BrowserPane) {
        let where_ = ElvisCatalog.shared.displayPath(dest)
        if plan.items.isEmpty {
            var why: [String] = []
            if !plan.sidecarsLeftOut.isEmpty { why.append("XMP sidecars are uploaded only when they are dragged on their own.") }
            if !plan.unreadable.isEmpty { why.append("Can't be read: \(names(plan.unreadable))") }
            job.change { $0.problems += why }
            finish(job, "Nothing to upload.")
            tell("Nothing to upload", why.isEmpty ? "There were no files to upload." : why.joined(separator: "\n"))
            return
        }
        var lines = ["Into \(where_). Nothing in Elvis is replaced, moved or removed."]
        if let col = collection {
            lines.append("Then the files uploaded are added to the collection \u{201C}\(col.name)\u{201D} (files skipped because they are in Elvis already are not - drag those from Elvis onto the collection).")
        }
        if !plan.folders.isEmpty { lines.append("\(n(plan.folders.count, "folder")) made in Elvis for the dragged folders (one that is there already is used as it is).") }
        lines.append("Each file is checked with Elvis just before it goes up: one already in Elvis under the same name is skipped (nothing is replaced); one that came from Elvis (it carries an Elvis ID) is skipped unless ticked below. Both are listed at the end.")
        let raws = plan.items.filter { $0.sidecar != nil }.count
        if raws > 0 {
            lines.append("\(n(raws, "RAW file")) have an XMP sidecar: where it is newer than its RAW and holds other metadata, it is embedded into the RAW on the drive first (checked, as every metadata write) - beside the upload, while the other files go up.")
        }
        if !plan.sidecarsLeftOut.isEmpty { lines.append("\(n(plan.sidecarsLeftOut.count, "XMP sidecar")) stay behind (an XMP goes up only when dragged on its own).") }
        if plan.hiddenLeftOut > 0 || !plan.linksLeftOut.isEmpty { lines.append("Hidden files and links stay behind (\(plan.hiddenLeftOut + plan.linksLeftOut.count)).") }
        if !plan.sameNameLeftOut.isEmpty { lines.append("\(n(plan.sameNameLeftOut.count, "file")) with a name already in this upload: left out - \(names(plan.sameNameLeftOut)).") }
        if !plan.unreadable.isEmpty { lines.append("Can't be read, left out: \(names(plan.unreadable)).") }
        guard let chosen = confirm("Upload \(n(plan.items.count, "file")) (\(size(plan.totalBytes))) to Elvis\(collection.map { " and add them to \u{201C}\($0.name)\u{201D}" } ?? "")?", lines, go: "Upload",
                                   options: [("Upload files that came from Elvis too (as new, separate assets)", false)], window: pane.view.window) else {
            finish(job, "Cancelled - nothing uploaded.")
            return
        }
        let fromElvisToo = chosen.first == true
        job.change { $0.total = plan.items.count; $0.totalBytes = plan.totalBytes; $0.status = "Waiting for the transfer before it" }
        queue.async { runUpload(job, plan, fromElvisToo: fromElvisToo, collection: collection) }
    }

    /// Embedding runs here, beside the upload (one RAW group at a time).
    private static let embedQueue = DispatchQueue(label: "photolab.elvis.embed", qos: .userInitiated)

    private static func runUpload(_ job: ElvisJob, _ plan: ElvisUploadPlan, fromElvisToo: Bool, collection: (id: String, name: String)? = nil) {
        guard let c = ElvisCatalog.shared.client else { job.change { $0.problems.append("Not logged in to Elvis.") }; finish(job, "Nothing uploaded."); return }
        let cat = ElvisCatalog.shared
        var badFolders: [String] = []
        for f in plan.folders where !job.stopped {
            if badFolders.contains(where: { f.lowercased().hasPrefix($0.lowercased() + "/") }) { continue }
            job.change { $0.status = "Making the Elvis folder \(f)" }
            do { try c.createFolder(f) } catch {
                badFolders.append(f)
                job.change { $0.problems.append("Folder \(f): \(message(error)) - its files were not uploaded.") }
            }
        }
        var sent = 0, inElvis = 0, fromElvis = 0, embedded = 0
        var sentIDs: [String] = []          // alpha.154: for the collection they were dropped on
        var sessionGone = false
        let readyLock = NSLock()
        var ready: [ElvisUploadPlan.Item] = []
        let embeds = DispatchGroup()

        func uploadOne(_ it: ElvisUploadPlan.Item) {
            let name = Paths.lastComponent(it.local)
            var e: Int32 = 0
            guard let info = Sys.lstatInfo(it.local, &e), info.isRegular else {
                job.change { $0.problems.append("\(name): can't be read any more - not uploaded."); $0.done += 1 }
                return
            }
            let base = job.state.bytes
            job.change { $0.status = "Uploading \(name)" }
            do {
                let r = try c.createAsset(file: it.local, size: info.size, at: it.assetPath, progress: { b in job.change { $0.bytes = base + b } },
                                          isCancelled: { job.stopped }, bytesPerSecond: { job.bytesPerSecond.value })
                // alpha.143 (user): Elvis counts bytes its own way - no answer error is the success; the sizes are logged
                if let held = r.size, held != info.size { Log.shared?.info("Elvis upload: \(name) - Elvis gives \(held) bytes, the file has \(info.size)") }
                sent += 1
                if !r.id.isEmpty { sentIDs.append(r.id) }
            } catch let x as ElvisError where x.code == 409 {
                inElvis += 1
                job.change { $0.notes.append("\(name): already in Elvis - skipped") }
            } catch {
                if !job.stopped { job.change { $0.problems.append("\(name): \(message(error))") } }
                if let x = error as? ElvisError, x.kind == .notLoggedIn { sessionGone = true }
            }
            job.change { $0.done += 1; $0.bytes = base + info.size }
            // alpha.146: a pause between files, if set (so others' work in Elvis is not queued behind this upload)
            let until = Date().addingTimeInterval(Double(job.pauseMs.value) / 1000)
            while Date() < until && !job.stopped { usleep(50_000) }
        }
        func drainReady() {
            while !job.stopped && !sessionGone {
                readyLock.lock()
                let next = ready.isEmpty ? nil : ready.removeFirst()
                readyLock.unlock()
                guard let it = next else { return }
                uploadOne(it)
            }
        }

        var i = 0
        let items = plan.items.filter { it in !badFolders.contains(where: { it.assetPath.lowercased().hasPrefix($0.lowercased() + "/") }) }
        if items.count < plan.items.count { job.change { $0.done += plan.items.count - items.count } }
        while i < items.count && !job.stopped && !sessionGone {
            let batch = Array(items[i..<min(items.count, i + 50)])
            i += 50
            job.change { $0.status = "Checking \(batch.count) files with Elvis" }
            var taken = Set<String>()
            do { taken = try cat.existingAssetPaths(batch.map { $0.assetPath }) } catch {
                job.change { $0.problems.append("Elvis couldn't be asked about the next files: \(message(error)) - stopped there.") }
                break
            }
            var marked = Set<String>()
            var needsEmbed = Set<String>()
            if let tool = App.ops.metadataTool {
                if !fromElvisToo {
                    let tag = ElvisUploadPlan.elvisIDTag(cat.fields)
                    for (f, v) in tool.read(["-" + tag], files: batch.map { $0.local })
                        where v.contains(where: { $0.key.hasSuffix(":ElvisID") && !ElvisClient.str($0.value).isEmpty }) { marked.insert(f) }
                }
                let candidates = batch.filter { it in
                    guard let sc = it.sidecar, !taken.contains(it.assetPath.lowercased()), !marked.contains(it.local) else { return false }
                    var e1: Int32 = 0, e2: Int32 = 0
                    guard let ri = Sys.lstatInfo(it.local, &e1), let si = Sys.lstatInfo(sc, &e2) else { return false }
                    return si.modified > ri.modified
                }
                if !candidates.isEmpty {
                    let r = tool.read(["-XMP:all"], files: candidates.flatMap { [$0.local, $0.sidecar ?? $0.local] })
                    for it in candidates where ElvisUploadPlan.sidecarNeedsEmbedding(raw: r[it.local] ?? [:], sidecar: r[it.sidecar ?? ""] ?? [:], sidecarNewer: true) {
                        needsEmbed.insert(it.local)
                    }
                }
            }
            var now: [ElvisUploadPlan.Item] = []
            var toEmbed: [ElvisUploadPlan.Item] = []
            for it in batch {
                let name = Paths.lastComponent(it.local)
                if taken.contains(it.assetPath.lowercased()) {
                    inElvis += 1
                    job.change { $0.notes.append("\(name): already in Elvis - skipped"); $0.done += 1; $0.bytes += it.size }
                } else if marked.contains(it.local) {
                    fromElvis += 1
                    job.change { $0.notes.append("\(name): came from Elvis (Elvis ID) - skipped"); $0.done += 1; $0.bytes += it.size }
                } else if needsEmbed.contains(it.local) {
                    toEmbed.append(it)
                } else {
                    now.append(it)
                }
            }
            if !toEmbed.isEmpty {
                embeds.enter()
                embedQueue.async {
                    defer { embeds.leave() }
                    if job.stopped { job.change { $0.done += toEmbed.count }; return }
                    let r = App.ops.embedSidecars(toEmbed.map { (image: $0.local, sidecar: $0.sidecar ?? "") }, isCancelled: { job.stopped })
                    let failed = Set(r.failed.map { $0.path })
                    for f in r.failed {
                        job.change { $0.problems.append("\(Paths.lastComponent(f.path)): kept back - its newer sidecar could not be embedded (\(f.why)), so the drive and Elvis would differ."); $0.done += 1 }
                    }
                    for note in r.notes { Log.shared?.info("Elvis upload: \(note)") }
                    let ok = toEmbed.filter { !failed.contains($0.local) }
                    if r.cancelled { job.change { $0.done += ok.count }; return }
                    readyLock.lock(); ready += ok; embedded += ok.count; readyLock.unlock()
                }
            }
            for it in now {
                if job.stopped || sessionGone { break }
                uploadOne(it)
                drainReady()
            }
            drainReady()
        }
        // what is still being embedded goes up as it comes
        while !job.stopped && !sessionGone {
            drainReady()
            if embeds.wait(timeout: .now() + 0.5) == .success { drainReady(); break }
            job.change { $0.status = "Embedding sidecars into their RAW files on the drive" }
        }
        if sessionGone { job.change { $0.problems.append("Elvis ended the session - log in again and drag the rest again (what is in Elvis already is skipped).") } }
        var summary = "\(n(sent, "file")) uploaded."
        if inElvis > 0 { summary += " \(inElvis) already in Elvis." }
        if fromElvis > 0 { summary += " \(fromElvis) from Elvis skipped." }
        if embedded > 0 { summary += " \(n(embedded, "sidecar")) embedded first." }
        if let col = collection {
            if sentIDs.isEmpty {
                summary += " Nothing added to \(col.name)."
            } else if sessionGone {
                job.change { $0.problems.append("Not added to \(col.name): the session ended - drag the uploaded files from Elvis onto it.") }
            } else {
                job.change { $0.status = "Adding \(n(sentIDs.count, "file")) to \(col.name)" }
                do {
                    let added = try c.addToCollection(col.id, assets: sentIDs)
                    summary += " \(n(added, "file")) added to \(col.name)."
                } catch {
                    job.change { $0.problems.append("Uploaded, but not added to \(col.name): \(message(error)) - drag them from Elvis onto it.") }
                }
            }
        }
        finish(job, summary)
    }

    // MARK: Collections and folders

    static func addToCollection(_ paths: [String], collection: String, from pane: BrowserPane) {
        let cat = ElvisCatalog.shared
        guard let col = cat.ref(collection), col.kind == .collection else { NSSound.beep(); return }
        let assets = paths.compactMap { cat.ref($0) }.filter { $0.kind == .asset && !$0.id.isEmpty }
        guard !assets.isEmpty else { NSSound.beep(); return }
        let colName = cat.title(collection)
        guard confirm("Add \(n(assets.count, "asset")) to the collection \u{201C}\(colName)\u{201D}?",
                      ["Nothing is copied or moved: the assets stay where they are, and the collection lists them.",
                       "Assets already in it are left as they are."], go: "Add", window: pane.view.window) != nil else { return }
        Elvis.whenLoggedIn { ok in
            guard ok else { return }
            let job = ElvisJob("Add to \(colName)")
            job.change { $0.total = assets.count }
            start(job, from: pane)
            queue.async {
                guard let c = cat.client else { finish(job, "Not logged in."); return }
                do {
                    let added = try c.addToCollection(col.id, assets: assets.map { $0.id })
                    job.change { $0.done = assets.count }
                    finish(job, "\(n(added, "asset")) added to \(colName).")
                } catch {
                    job.change { $0.problems.append(message(error)) }
                    finish(job, "Nothing added.")
                }
            }
        }
    }

    /// Asks for a name; nil when cancelled.
    private static func askName(_ title: String, _ text: String, _ start: String, go: String, window: NSWindow?) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Cancel")
        let b = a.addButton(withTitle: go)
        b.keyEquivalent = ""
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        f.stringValue = start
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertSecondButtonReturn else { return nil }
        let name = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.hasPrefix(".") || FileOperations.nameProblem(name) != nil {
            tell("That name can't be used", "Use a name without / that doesn't start with a dot.")
            return nil
        }
        return name
    }

    static func newFolder(in pane: BrowserPane) {
        let dir = pane.currentPath
        guard ElvisDrag.canUploadInto(dir) else {
            tell("Not here", "A new Elvis folder goes inside an Elvis folder (not at the top, not in a collection).")
            return
        }
        let where_ = ElvisCatalog.shared.displayPath(dir)
        guard let name = askName("New folder in Elvis", "It is made in \(where_). Nothing else changes.", "untitled folder",
                                 go: "Make Folder", window: pane.view.window) else { return }
        let target = ElvisUploadPlan.join(ElvisCatalog.elvisPath(dir), name)
        Elvis.whenLoggedIn { ok in
            guard ok else { return }
            Elvis.queue.async {
                var err: String? = nil
                do {
                    guard let c = ElvisCatalog.shared.client else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
                    let there = try c.browse(ElvisCatalog.elvisPath(dir)).contains { ElvisClient.str($0["name"]).lowercased() == name.lowercased() }
                    if there { throw ElvisError(.blocked, "\u{201C}\(name)\u{201D} is already there.") }
                    try c.createFolder(target)
                } catch { err = message(error) }
                DispatchQueue.main.async {
                    if let e = err { tell("The folder was not made", e) } else { Elvis.reloadPanes() }
                }
            }
        }
    }

    static func newCollection(in pane: BrowserPane) {
        let dir = pane.currentPath
        guard ElvisDrag.canUploadInto(dir) else {
            tell("Not here", "A new collection goes inside an Elvis folder (not at the top, not in another collection).")
            return
        }
        let where_ = ElvisCatalog.shared.displayPath(dir)
        guard var name = askName("New collection in Elvis", "It is made in \(where_), empty. Drag assets onto it to add them.", "untitled collection",
                                 go: "Make Collection", window: pane.view.window) else { return }
        if name.lowercased().hasSuffix(".collection") { name = String(name.dropLast(".collection".count)) }
        let target = ElvisUploadPlan.join(ElvisCatalog.elvisPath(dir), name + ".collection")
        Elvis.whenLoggedIn { ok in
            guard ok else { return }
            Elvis.queue.async {
                var err: String? = nil
                do {
                    guard let c = ElvisCatalog.shared.client else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
                    _ = try c.createCollection(target)
                } catch { err = message(error) }
                DispatchQueue.main.async {
                    if let e = err { tell("The collection was not made", e) } else { Elvis.reloadPanes() }
                }
            }
        }
    }
}

// MARK: - Commands

extension BrowserPane {
    /// File > Download from Elvis... (Elvis panes).
    @objc func downloadFromElvis(_ sender: Any?) { ElvisTransfer.downloadChoosingFolder(from: self) }
    /// File > New Elvis Collection... (Elvis panes).
    @objc func newElvisCollection(_ sender: Any?) { ElvisTransfer.newCollection(in: self) }

    static let elvisOnlyCommands: Set<String> = ["downloadFromElvis:", "newElvisCollection:"]
    /// Commands an Elvis pane has although Archives don't (alpha.141).
    static let elvisAllowed: Set<String> = ["newFolder:", "downloadFromElvis:", "newElvisCollection:"]
}

// MARK: - The Transfers tool (Elvis Tools)

final class ElvisTransfersTool: NSObject, ElvisTool {
    let view: NSView = FillView()
    private let stack = NSStackView()
    private let clear = NSButton(title: "Clear Finished", target: nil, action: nil)
    private let empty = NSTextField(wrappingLabelWithString: "Downloads and uploads show here. Drag Elvis assets onto a folder to download them; drag files onto an Elvis folder to upload them - each is confirmed first.")

    override init() {
        super.init()
        let tm = ThemeManager.shared
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        empty.font = NSFont.systemFont(ofSize: 11)
        empty.textColor = tm.secondaryText
        clear.bezelStyle = .rounded
        clear.controlSize = .small
        clear.target = self
        clear.action = #selector(clearFinished(_:))
        let doc = FlippedView()
        doc.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        doc.translatesAutoresizingMaskIntoConstraints = false
        for v in [empty, clear, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            clear.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            clear.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            empty.topAnchor.constraint(equalTo: clear.bottomAnchor, constant: 6),
            empty.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            empty.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: clear.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -8),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: ElvisJobs.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: RestoreDownloads.changed, object: nil)
        rebuild()
    }

    func follow(_ pane: BrowserPane?) {}

    @objc private func changed(_ n: Notification) { rebuild() }
    @objc private func clearFinished(_ sender: Any?) { ElvisJobs.shared.clearFinished() }

    private var rows: [ObjectIdentifier: ElvisJobRow] = [:]

    private var restoreRows: [String: RestoreJobRow] = [:]

    private func rebuild() {
        let jobs = ElvisJobs.shared.jobs
        // alpha.150: restore-and-download jobs first (they wait for tape, possibly for hours)
        let restores = RestoreDownloads.shared.jobs
        var keepR: [String: RestoreJobRow] = [:]
        for j in restores {
            let r = restoreRows[j.id] ?? RestoreJobRow(j)
            r.refresh(j)
            keepR[j.id] = r
        }
        restoreRows = keepR
        let wantedTop: [NSView] = restores.compactMap { keepR[$0.id] }
        let haveTop = stack.arrangedSubviews.filter { $0 is RestoreJobRow }
        if haveTop.count != wantedTop.count || zip(haveTop, wantedTop).contains(where: { $0.0 !== $0.1 }) {
            for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
            for v in wantedTop {
                stack.addArrangedSubview(v)
                v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        empty.isHidden = !jobs.isEmpty || !restores.isEmpty
        clear.isEnabled = jobs.contains { $0.state.finished }
        let ids = jobs.map { ObjectIdentifier($0) }
        let jobViews = stack.arrangedSubviews.filter { $0 is ElvisJobRow }
        if jobViews.count != jobs.count || zip(jobViews, ids).contains(where: { ($0.0 as? ElvisJobRow).map { ObjectIdentifier($0.job) } != $0.1 }) {
            for v in jobViews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
            var keep: [ObjectIdentifier: ElvisJobRow] = [:]
            for j in jobs {
                let r = rows[ObjectIdentifier(j)] ?? ElvisJobRow(j)
                keep[ObjectIdentifier(j)] = r
                stack.addArrangedSubview(r)
                r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            rows = keep
        }
        for v in stack.arrangedSubviews { (v as? ElvisJobRow)?.refresh() }
    }
}

final class ElvisJobRow: NSView {
    let job: ElvisJob
    private let title = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let bar = NSProgressIndicator()
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let paceButton = NSButton(title: "\u{2699}\u{FE0E}", target: nil, action: nil)
    private let problemsButton = NSButton(title: "Details\u{2026}", target: nil, action: nil)
    /// alpha.171 (user): a pulsing yellow outline around the progress bar while a pause or speed limit is on, so a
    /// limit isn't left on by accident.
    private let limitOutline = NSView()
    private var outlinePulsing = false

    init(_ j: ElvisJob) {
        job = j
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 70))
        let tm = ThemeManager.shared
        title.font = tm.smallBoldFont
        title.textColor = tm.text
        title.lineBreakMode = .byTruncatingMiddle
        title.stringValue = j.title
        status.font = NSFont.systemFont(ofSize: 10)
        status.textColor = tm.secondaryText
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.controlSize = .small
        bar.style = .bar
        for b in [stopButton, problemsButton] { b.bezelStyle = .rounded; b.controlSize = .small; b.target = self }
        stopButton.action = #selector(stopClicked(_:))
        paceButton.bezelStyle = .rounded
        paceButton.controlSize = .small
        paceButton.target = self
        paceButton.action = #selector(paceClicked(_:))
        paceButton.toolTip = "Slow this upload down: a pause between files, or a speed limit"
        if #available(macOS 11.0, *), let i = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Upload speed") {
            paceButton.image = i
            paceButton.imagePosition = .imageOnly
        }
        problemsButton.action = #selector(problemsClicked(_:))
        limitOutline.wantsLayer = true
        limitOutline.layer?.borderColor = NSColor.systemYellow.cgColor
        limitOutline.layer?.borderWidth = 2
        limitOutline.layer?.cornerRadius = 4
        limitOutline.isHidden = true
        limitOutline.toolTip = "A pause between files or a speed limit is on for this upload (the gear button changes it)"
        for v in [title, status, bar, stopButton, problemsButton, paceButton] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        limitOutline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(limitOutline, positioned: .below, relativeTo: bar)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: paceButton.leadingAnchor, constant: -6),
            paceButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            paceButton.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -4),
            stopButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            stopButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            problemsButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            problemsButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            status.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 3),
            status.leadingAnchor.constraint(equalTo: leadingAnchor),
            status.trailingAnchor.constraint(equalTo: trailingAnchor),
            status.bottomAnchor.constraint(equalTo: bottomAnchor),
            limitOutline.topAnchor.constraint(equalTo: bar.topAnchor, constant: -3),
            limitOutline.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: 3),
            limitOutline.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: -3),
            limitOutline.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 3),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func refresh() {
        let s = job.state
        var line = s.status
        if s.total > 0 && !s.finished { line = "\(s.done) of \(s.total)  \u{00B7}  " + line }
        if s.totalBytes > 0 && !s.finished {
            line += "  \u{00B7}  " + ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .file) + " of " + ByteCountFormatter.string(fromByteCount: s.totalBytes, countStyle: .file)
        }
        if !s.finished && job.isUpload {
            let bps = job.bytesPerSecond.value, ms = job.pauseMs.value
            if bps > 0 { line += String(format: "  \u{00B7}  at most %.1f Mbps", Double(bps) * 8 / 1_000_000) }
            if ms > 0 { line += "  \u{00B7}  \(ms) ms between files" }
        }
        status.stringValue = line
        bar.doubleValue = s.totalBytes > 0 ? Double(s.bytes) / Double(s.totalBytes) : (s.total > 0 ? Double(s.done) / Double(s.total) : 0)
        bar.isHidden = s.finished
        stopButton.isHidden = s.finished
        paceButton.isHidden = s.finished || !job.isUpload
        stopButton.isEnabled = !job.stopped
        problemsButton.isHidden = !s.finished || (s.problems.isEmpty && s.notes.isEmpty)
        let limited = !s.finished && job.isUpload && (job.bytesPerSecond.value > 0 || job.pauseMs.value > 0)
        if limited != outlinePulsing {
            outlinePulsing = limited
            limitOutline.isHidden = !limited
            if limited {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1
                pulse.toValue = 0.25
                pulse.duration = 0.9
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                limitOutline.layer?.add(pulse, forKey: "pulse")
            } else {
                limitOutline.layer?.removeAnimation(forKey: "pulse")
            }
        }
    }

    /// alpha.146 (user): the upload's pace - changed while it runs; no limit unless set here.
    @objc private func paceClicked(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Upload speed"
        a.informativeText = "So a large upload doesn't queue up Elvis while others work. 0 = no limit. Counts at once, for this upload"
            + (Elvis.keepUploadPace ? " and the next ones (Settings > Elvis)." : " only (Settings > Elvis can keep it for the next uploads).")
        let pause = NSTextField(frame: NSRect(x: 230, y: 30, width: 90, height: 22))
        let mbps = NSTextField(frame: NSRect(x: 230, y: 0, width: 90, height: 22))
        pause.stringValue = "\(job.pauseMs.value)"
        let cur = Double(job.bytesPerSecond.value) * 8 / 1_000_000
        mbps.stringValue = cur > 0 ? String(format: "%g", cur) : "0"
        let l1 = NSTextField(labelWithString: "Pause between files (milliseconds):")
        let l2 = NSTextField(labelWithString: "Speed limit (Mbps):")
        l1.frame = NSRect(x: 0, y: 32, width: 225, height: 18)
        l2.frame = NSRect(x: 0, y: 2, width: 225, height: 18)
        for l in [l1, l2] { l.alignment = .right }
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 54))
        for v in [l1, l2, pause, mbps] as [NSView] { box.addSubview(v) }
        a.accessoryView = box
        a.addButton(withTitle: "Set")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = pause
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let ms = max(0, min(600_000, Int(pause.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0))
        let m = max(0, Double(mbps.stringValue.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0)
        job.pauseMs.value = ms
        job.bytesPerSecond.value = m > 0 ? max(16_000, Int(m * 1_000_000 / 8)) : 0
        Elvis.lastUploadPauseMs = job.pauseMs.value                  // alpha.171: for the next upload, if kept
        Elvis.lastUploadBytesPerSecond = job.bytesPerSecond.value
        Log.shared?.info("Elvis upload pace: \(ms) ms between files, \(m > 0 ? String(format: "%g Mbps", m) : "no speed limit")")
        refresh()
    }

    @objc private func stopClicked(_ sender: Any?) {
        job.stop.value = 1
        job.change { $0.status = "Stopping after this file\u{2026}" }
    }

    @objc private func problemsClicked(_ sender: Any?) {
        let st = job.state
        let p = (st.problems.isEmpty ? [] : ["Problems:"] + st.problems) + (st.notes.isEmpty ? [] : ["Skipped on purpose:"] + st.notes)
        let a = NSAlert()
        a.messageText = job.title
        a.informativeText = p.prefix(40).joined(separator: "\n") + (p.count > 40 ? "\n\u{2026} and \(p.count - 40) more (all in the log)" : "")
        a.addButton(withTitle: "OK")
        a.runModal()
        for l in p { Log.shared?.info("Elvis transfer problem: \(l)") }
    }
}
