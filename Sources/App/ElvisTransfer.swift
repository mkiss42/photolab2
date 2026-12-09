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
    }
    let title: String
    let stop = AtomicFlag()
    private let lock = NSLock()
    private var s = State()

    init(_ title: String) { self.title = title }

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
        if let p = pane { ElvisTools.shared.open("transfers", for: p) }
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
        if plan.items.isEmpty && plan.taken.isEmpty {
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
            lines.append("\(n(plan.archived.count, "asset")) archived (on tape) will not be downloaded - restore them first: \(names(plan.archived.map { $0.name }))")
        }
        if plan.notAssets > 0 { lines.append("\(n(plan.notAssets, "folder or collection")) left out: only assets download.") }
        if !plan.taken.isEmpty { lines.append("\(n(plan.taken.count, "name")) already in the folder: \(names(plan.taken.map { $0.name })).") }
        if let e = error { lines.append("Elvis didn't answer for some: \(e)") }
        let total = plan.totalBytes + plan.taken.reduce(Int64(0)) { $0 + $1.size }
        if let f = free, total > f {
            tell("Not enough free space", "The download needs \(size(total)); \u{201C}\(folder)\u{201D} has \(size(f)) free. Nothing was downloaded.")
            return
        }
        let opts: [(String, Bool)] = plan.taken.isEmpty ? [] : [("Download those \(plan.taken.count) too, with a number (\u{201C}name 2.jpg\u{201D})", false)]
        guard let chosen = confirm("Download \(n(plan.items.count, "original")) (\(size(plan.totalBytes))) from Elvis?", lines,
                                   go: "Download", options: opts, window: pane?.view.window) else { return }
        let items = plan.items + (chosen.first == true ? plan.taken : [])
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

    static func upload(_ sources: [String], into dest: String, from pane: BrowserPane) {
        guard ElvisDrag.canUploadInto(dest), !sources.isEmpty, !sources.contains(where: { VirtualPlaces.isVirtual($0) }) else { NSSound.beep(); return }
        let cat = ElvisCatalog.shared
        let elvisDir = ElvisCatalog.elvisPath(dest)
        Elvis.whenLoggedIn { ok in
            guard ok else { return }
            let job = ElvisJob("Upload to \(ElvisCatalog.shared.displayPath(dest))")
            job.change { $0.status = "Getting ready: looking at \(n(sources.count, "item")) and asking Elvis" }
            start(job, from: pane)
            Elvis.queue.async {
                let dragged: [(path: String, node: ElvisUploadPlan.Node)] = sources.compactMap { p in
                    var e: Int32 = 0
                    guard let i = Sys.lstatInfo(p, &e) else { return nil }
                    return (path: p, node: ElvisUploadPlan.Node(name: Paths.lastComponent(p), isDir: i.isDirectory, isLink: i.isSymlink, size: i.size, modified: i.modified))
                }
                var plan = ElvisUploadPlan.make(dragged: dragged, into: elvisDir, children: localChildren, sidecarFor: { Sidecars.find(for: $0) })
                var problem: String? = nil
                var inElvis: [ElvisUploadPlan.Item] = []
                do { inElvis = plan.takeOut(existing: try cat.existingAssetPaths(plan.items.map { $0.assetPath })) } catch { problem = message(error) }
                // what came from Elvis (Elvis writes its asset id into every file it hands out)
                var fromElvis: [ElvisUploadPlan.Item] = []
                var embed: [(image: String, sidecar: String)] = []
                if problem == nil, let tool = App.ops.metadataTool {
                    let tag = ElvisUploadPlan.elvisIDTag(cat.fields)
                    var marked = Set<String>()
                    var i = 0
                    let files = plan.items.map { $0.local }
                    while i < files.count && !job.stopped {
                        let chunk = Array(files[i..<min(files.count, i + 100)])
                        i += 100
                        job.change { $0.status = "Getting ready: reading \(min(i, files.count)) of \(files.count) files" }
                        for (f, v) in tool.read(["-" + tag], files: chunk) where v.contains(where: { $0.key.hasSuffix(":ElvisID") && !ElvisClient.str($0.value).isEmpty }) {
                            marked.insert(f)
                        }
                    }
                    fromElvis = plan.items.filter { marked.contains($0.local) }
                    // sidecars newer than their RAW, with values the RAW doesn't hold: embedded on the drive first
                    for it in plan.items {
                        guard let sc = it.sidecar else { continue }
                        var e1: Int32 = 0, e2: Int32 = 0
                        guard let ri = Sys.lstatInfo(it.local, &e1), let si = Sys.lstatInfo(sc, &e2), si.modified > ri.modified else { continue }
                        let r = tool.read(["-XMP:all"], files: [it.local, sc])
                        if ElvisUploadPlan.sidecarNeedsEmbedding(raw: r[it.local] ?? [:], sidecar: r[sc] ?? [:], sidecarNewer: true) {
                            embed.append((it.local, sc))
                        }
                    }
                }
                DispatchQueue.main.async {
                    if job.stopped { finish(job, "Nothing uploaded."); return }
                    if let p = problem {
                        job.change { $0.problems.append(p) }
                        finish(job, "Nothing uploaded.")
                        tell("Elvis couldn't be asked", p + "\nNothing was uploaded.")
                        return
                    }
                    confirmUpload(job, plan, inElvis: inElvis, fromElvis: fromElvis, embed: embed, dest: dest, from: pane)
                }
            }
        }
    }

    private static func confirmUpload(_ job: ElvisJob, _ plan: ElvisUploadPlan, inElvis: [ElvisUploadPlan.Item], fromElvis: [ElvisUploadPlan.Item],
                                      embed: [(image: String, sidecar: String)], dest: String, from pane: BrowserPane) {
        let where_ = ElvisCatalog.shared.displayPath(dest)
        if plan.items.isEmpty {
            var why: [String] = []
            if !inElvis.isEmpty { why.append("\(n(inElvis.count, "file")) already in Elvis there (nothing is replaced).") }
            if !plan.sidecarsLeftOut.isEmpty { why.append("XMP sidecars are uploaded only when they are dragged on their own.") }
            if !plan.unreadable.isEmpty { why.append("Can't be read: \(names(plan.unreadable))") }
            job.change { $0.problems += why }
            finish(job, "Nothing to upload.")
            tell("Nothing to upload", why.isEmpty ? "There were no files to upload." : why.joined(separator: "\n"))
            return
        }
        var lines = ["Into \(where_). Nothing in Elvis is replaced, moved or removed."]
        let newFolders = plan.folders.count
        if newFolders > 0 { lines.append("\(n(newFolders, "folder")) made in Elvis for the dragged folders (one that is there already is used as it is).") }
        if !inElvis.isEmpty { lines.append("\(n(inElvis.count, "file")) already in Elvis under the same name: skipped - \(names(inElvis.map { $0.local })).") }
        if !plan.sidecarsLeftOut.isEmpty { lines.append("\(n(plan.sidecarsLeftOut.count, "XMP sidecar")) stay behind (an XMP goes up only when dragged on its own).") }
        if !embed.isEmpty {
            lines.append("\(n(embed.count, "RAW file")) have a newer XMP sidecar with other metadata: it is embedded into the RAW on the drive first (checked, as every metadata write), then the RAW is uploaded - \(names(embed.map { $0.image })).")
        }
        if !fromElvis.isEmpty {
            lines.append("\(n(fromElvis.count, "file")) came from Elvis (they carry an Elvis ID): uploading makes new, separate assets - \(names(fromElvis.map { $0.local })).")
        }
        if plan.hiddenLeftOut > 0 || !plan.linksLeftOut.isEmpty { lines.append("Hidden files and links stay behind (\(plan.hiddenLeftOut + plan.linksLeftOut.count)).") }
        if !plan.sameNameLeftOut.isEmpty { lines.append("\(n(plan.sameNameLeftOut.count, "file")) with a name already in this upload: left out - \(names(plan.sameNameLeftOut)).") }
        if !plan.unreadable.isEmpty { lines.append("Can't be read, left out: \(names(plan.unreadable)).") }
        let opts: [(String, Bool)] = fromElvis.isEmpty ? [] : [("Upload the \(fromElvis.count) that came from Elvis too (as new assets)", false)]
        guard let chosen = confirm("Upload \(n(plan.items.count, "file")) (\(size(plan.totalBytes))) to Elvis?", lines, go: "Upload", options: opts,
                                   window: pane.view.window) else {
            finish(job, "Cancelled - nothing uploaded.")
            return
        }
        var p = plan
        if chosen.first != true, !fromElvis.isEmpty {
            let out = p.takeOut(locals: Set(fromElvis.map { $0.local }))
            job.change { $0.problems += out.map { "\(Paths.lastComponent($0.local)): came from Elvis - left out (not ticked)" } }
        }
        let keep = Set(p.items.map { $0.local })
        let embedNow = embed.filter { keep.contains($0.image) }
        job.change { $0.total = p.items.count; $0.totalBytes = p.totalBytes; $0.status = "Waiting for the transfer before it" }
        queue.async { runUpload(job, p, embed: embedNow) }
    }

    private static func runUpload(_ job: ElvisJob, _ planIn: ElvisUploadPlan, embed: [(image: String, sidecar: String)]) {
        guard let c = ElvisCatalog.shared.client else { job.change { $0.problems.append("Not logged in to Elvis.") }; finish(job, "Nothing uploaded."); return }
        var items = planIn.items
        if !embed.isEmpty && !job.stopped {
            job.change { $0.status = "Embedding \(n(embed.count, "sidecar")) into their RAW files on the drive" }
            let r = App.ops.embedSidecars(embed, isCancelled: { job.stopped })
            let failed = Set(r.failed.map { $0.path })
            for f in r.failed { job.change { $0.problems.append("\(Paths.lastComponent(f.path)): kept back - its newer sidecar could not be embedded (\(f.why)), so the drive and Elvis would differ.") } }
            for note in r.notes { Log.shared?.info("Elvis upload: \(note)") }
            items.removeAll { failed.contains($0.local) }
            if r.cancelled { job.change { $0.problems.append("Stopped while embedding sidecars.") } }
        }
        var badFolders: [String] = []
        for f in planIn.folders where !job.stopped {
            if badFolders.contains(where: { f.lowercased().hasPrefix($0.lowercased() + "/") }) { continue }
            job.change { $0.status = "Making the Elvis folder \(f)" }
            do { try c.createFolder(f) } catch {
                badFolders.append(f)
                job.change { $0.problems.append("Folder \(f): \(message(error)) - its files were not uploaded.") }
            }
        }
        var base: Int64 = 0
        var sent = 0
        for it in items {
            if job.stopped { break }
            let name = Paths.lastComponent(it.local)
            if badFolders.contains(where: { it.assetPath.lowercased().hasPrefix($0.lowercased() + "/") }) { job.change { $0.done += 1 }; continue }
            var e: Int32 = 0
            guard let info = Sys.lstatInfo(it.local, &e), info.isRegular else {
                job.change { $0.problems.append("\(name): can't be read any more - not uploaded."); $0.done += 1 }
                continue
            }
            job.change { $0.status = "Uploading \(name)" }
            do {
                let r = try c.createAsset(file: it.local, size: info.size, at: it.assetPath, progress: { b in job.change { $0.bytes = base + b } },
                                          isCancelled: { job.stopped })
                if let held = r.size, held != info.size {
                    job.change { $0.problems.append("\(name): Elvis holds \(held) bytes, the file has \(info.size) - look at it in Elvis.") }
                }
                sent += 1
            } catch {
                let m = message(error)
                if !job.stopped { job.change { $0.problems.append("\(name): \(m)") } }
                if let x = error as? ElvisError, x.kind == .notLoggedIn { break }
            }
            base += info.size
            job.change { $0.done += 1; $0.bytes = base }
        }
        finish(job, "\(n(sent, "file")) uploaded.")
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
        rebuild()
    }

    func follow(_ pane: BrowserPane?) {}

    @objc private func changed(_ n: Notification) { rebuild() }
    @objc private func clearFinished(_ sender: Any?) { ElvisJobs.shared.clearFinished() }

    private var rows: [ObjectIdentifier: ElvisJobRow] = [:]

    private func rebuild() {
        let jobs = ElvisJobs.shared.jobs
        empty.isHidden = !jobs.isEmpty
        clear.isEnabled = jobs.contains { $0.state.finished }
        let ids = jobs.map { ObjectIdentifier($0) }
        if stack.arrangedSubviews.count != jobs.count || zip(stack.arrangedSubviews, ids).contains(where: { ($0.0 as? ElvisJobRow).map { ObjectIdentifier($0.job) } != $0.1 }) {
            for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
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
    private let problemsButton = NSButton(title: "Problems\u{2026}", target: nil, action: nil)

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
        problemsButton.action = #selector(problemsClicked(_:))
        for v in [title, status, bar, stopButton, problemsButton] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: stopButton.leadingAnchor, constant: -6),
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
        status.stringValue = line
        bar.doubleValue = s.totalBytes > 0 ? Double(s.bytes) / Double(s.totalBytes) : (s.total > 0 ? Double(s.done) / Double(s.total) : 0)
        bar.isHidden = s.finished
        stopButton.isHidden = s.finished
        stopButton.isEnabled = !job.stopped
        problemsButton.isHidden = !s.finished || s.problems.isEmpty
    }

    @objc private func stopClicked(_ sender: Any?) {
        job.stop.value = 1
        job.change { $0.status = "Stopping after this file\u{2026}" }
    }

    @objc private func problemsClicked(_ sender: Any?) {
        let p = job.state.problems
        let a = NSAlert()
        a.messageText = job.title
        a.informativeText = p.prefix(40).joined(separator: "\n") + (p.count > 40 ? "\n\u{2026} and \(p.count - 40) more (all in the log)" : "")
        a.addButton(withTitle: "OK")
        a.runModal()
        for l in p { Log.shared?.info("Elvis transfer problem: \(l)") }
    }
}
