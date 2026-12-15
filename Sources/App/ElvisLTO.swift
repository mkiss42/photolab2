// ElvisLTO.swift
// 1.0.0-alpha.150 (user, Decision Log 2026-12-10 "Restores"): restores from LTO tape, through the lab's archive
// service (Core/ArchiveService.swift).
//   - Settings > Elvis: LTO interaction on/off, the archive service's address.
//   - The LTO tool (Elvis Tools): restore the selected archived assets (a click, confirmed - every restore is
//     deliberate); the restore list, every 5 seconds while the tool shows; a double-click finds the asset.
//   - Restore and download: a download of archived assets can ask, ticked by the user, for a restore and download
//     them into the folder when they are back. One saved job per drop (it survives quitting), the assets' states
//     inside it; shown in Transfers with what to do when something goes wrong (folder gone, back on tape again,
//     download failed). Watched once a minute while PhotoLab runs and is logged in to Elvis.
// Nothing here ever asks for a restore by itself.

import AppKit

extension Elvis {
    /// alpha.171 (user): new uploads start with the last upload's pause and speed limit (Settings > Elvis; off at first).
    static var keepUploadPace: Bool {
        get { return UserDefaults.standard.bool(forKey: "elvis.upload.keepPace") }
        set { UserDefaults.standard.set(newValue, forKey: "elvis.upload.keepPace") }
    }
    /// The last upload's pause between files (milliseconds) and speed limit (bytes a second; 0: none).
    static var lastUploadPauseMs: Int {
        get { return UserDefaults.standard.integer(forKey: "elvis.upload.lastPauseMs") }
        set { UserDefaults.standard.set(newValue, forKey: "elvis.upload.lastPauseMs") }
    }
    static var lastUploadBytesPerSecond: Int {
        get { return UserDefaults.standard.integer(forKey: "elvis.upload.lastBytesPerSecond") }
        set { UserDefaults.standard.set(newValue, forKey: "elvis.upload.lastBytesPerSecond") }
    }

    static var ltoEnabled: Bool {
        get { return UserDefaults.standard.bool(forKey: "elvis.lto.enabled") }
        set { UserDefaults.standard.set(newValue, forKey: "elvis.lto.enabled") }
    }
    static var archiveServiceAddress: String {
        get { return UserDefaults.standard.string(forKey: "elvis.lto.service") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "elvis.lto.service") }
    }
    /// The archive service, when LTO interaction is on and its address is set; else why not, in words.
    static func archiveService() -> (service: ArchiveService?, why: String) {
        guard ltoEnabled else { return (nil, "LTO interaction is off (Settings > Elvis).") }
        let a = archiveServiceAddress
        guard !a.isEmpty else { return (nil, "The archive service's address is not set (Settings > Elvis).") }
        guard let s = ArchiveService(base: a) else { return (nil, "The archive service's address is not an http(s) address (Settings > Elvis).") }
        return (s, "")
    }
    /// alpha.154: the Elvis folder the bar's No Vault leaves out (e.g. /Vault); empty: No Vault can't be ticked.
    static var vaultFolder: String {
        get { return UserDefaults.standard.string(forKey: "elvis.vault") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "elvis.vault") }
    }
    /// alpha.151: the tape library's address (https://server) - its queue is shown in the LTO tool.
    static var tapeLibraryAddress: String {
        get { return UserDefaults.standard.string(forKey: "elvis.lto.tapes") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "elvis.lto.tapes") }
    }
    /// The Elvis user restores are asked for (the one logged in to Elvis).
    static var restoreUser: String { return ElvisCatalog.shared.client?.username ?? "" }
}

// MARK: - Asking for a restore (always a click)

enum ElvisRestore {
    /// The selected archived assets' ids, after the user confirms. `then` gets nil or the problem in words.
    static func request(_ ids: [String], names: [String], window: NSWindow?, then: @escaping (String?) -> Void) {
        let (svc, why) = Elvis.archiveService()
        guard let s = svc else { ElvisTransfer.tell("Restores are not available", why); then(why); return }
        let user = Elvis.restoreUser
        guard !user.isEmpty else { ElvisTransfer.tell("Log in to Elvis first", "A restore is asked for under the Elvis user logged in."); then("not logged in"); return }
        let shown = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? " \u{2026} (+\(names.count - 4))" : "")
        guard ElvisTransfer.confirm("Restore \(ids.count) asset\(ids.count == 1 ? "" : "s") from tape?",
                                    ["\(shown)",
                                     "The tape robot fetches them; when a tape is not in the machine, the archive person is told and puts it in on the next round - it can take hours.",
                                     "A restore can't be stopped once asked for.",
                                     "Watch it in the LTO tool: an asset is back when its restore is done and Elvis shows it without the tape badge."],
                                    go: "Restore", window: window) != nil else { then("cancelled"); return }
        Elvis.queue.async {
            var problem: String? = nil
            do {
                let answer = try s.restore(ids: ids, user: user)
                Log.shared?.info("LTO: restore asked for \(ids.count) asset(s); the service said: \(answer.prefix(120))")
            } catch let e as ArchiveError { problem = e.message } catch { problem = "\(error)" }
            DispatchQueue.main.async {
                if let p = problem { ElvisTransfer.tell("The restore was not asked for", p + "\nNothing was requested.") }
                then(problem)
            }
        }
    }
}

// MARK: - Restore and download jobs (saved, watched)

final class RestoreDownloads {
    static let shared = RestoreDownloads()
    static let changed = Notification.Name("PhotoLabRestoreDownloadsChanged")
    private(set) var jobs: [RestoreDownload] = []           // main thread
    private(set) var lastProblem = ""                        // the archive service or Elvis not reachable, in words
    private var timer: Timer?
    private var busy = false
    private var loaded = false

    private var file: String { return Paths.join(App.files.supportDir, "ElvisRestoreDownloads.json") }

    func load() {
        guard !loaded else { return }
        loaded = true
        if let d = FileManager.default.contents(atPath: file), let j = try? JSONDecoder().decode([RestoreDownload].self, from: d) { jobs = j }
        startWatching()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(jobs) { _ = App.files.writeData(d, to: file) }
        NotificationCenter.default.post(name: RestoreDownloads.changed, object: nil)
    }

    func add(_ assets: [ElvisDownloadPlan.Source], into dir: String) {
        load()
        let j = RestoreDownload(id: UUID().uuidString, created: Date().timeIntervalSince1970, dest: dir,
                                assets: assets.map { RestoreDownload.Asset(id: $0.id, name: $0.name, path: $0.path, size: $0.size, state: .waiting, note: "", seenBack: false) })
        jobs.insert(j, at: 0)
        save()
        startWatching()
        Log.shared?.info("LTO: watching \(assets.count) restore(s) to download into a folder")
    }

    func dismiss(_ id: String) { jobs.removeAll { $0.id == id }; save() }

    func setDestination(_ id: String, _ dir: String) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].dest = dir
        for k in jobs[i].assets.indices where jobs[i].assets[k].state == .destinationMissing { jobs[i].assets[k].state = .waiting }
        save()
        tick()
    }

    func retryFailed(_ id: String) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        for k in jobs[i].assets.indices where jobs[i].assets[k].state == .failed { jobs[i].assets[k].state = .waiting; jobs[i].assets[k].note = "" }
        save()
        tick()
    }

    /// Request Restore Again (a click) for what went back to tape.
    func restoreAgain(_ id: String, window: NSWindow?) {
        guard let j = jobs.first(where: { $0.id == id }) else { return }
        let again = j.assets.filter { $0.state == .backOnTape }
        guard !again.isEmpty else { return }
        ElvisRestore.request(again.map { $0.id }, names: again.map { $0.name }, window: window) { [weak self] problem in
            guard problem == nil, let s = self, let i = s.jobs.firstIndex(where: { $0.id == id }) else { return }
            for k in s.jobs[i].assets.indices where s.jobs[i].assets[k].state == .backOnTape {
                s.jobs[i].assets[k].state = .waiting; s.jobs[i].assets[k].seenBack = false
            }
            s.save()
        }
    }

    private func startWatching() {
        guard timer == nil, jobs.contains(where: { $0.active }) else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.tick() }
    }

    /// Once a minute: the restore list and Elvis's archived flags of the waiting assets; what is back is downloaded.
    func tick() {
        guard !busy else { return }
        guard jobs.contains(where: { $0.active }) else { timer?.invalidate(); timer = nil; return }
        let (svc, why) = Elvis.archiveService()
        let cat = ElvisCatalog.shared
        guard let s = svc else { lastProblem = why; NotificationCenter.default.post(name: RestoreDownloads.changed, object: nil); return }
        guard let c = cat.client, c.isLoggedIn, !cat.archivedField.isEmpty else {
            lastProblem = "Log in to Elvis to go on watching the restores."
            NotificationCenter.default.post(name: RestoreDownloads.changed, object: nil)
            return
        }
        busy = true
        let snapshot = jobs
        let field = cat.archivedField
        ElvisTransfer.queue.async { [weak self] in
            var problem = ""
            var statuses: [String: Int?] = [:]
            var archived: [String: Bool] = [:]
            var updated = snapshot
            do {
                statuses = ArchiveService.latestStatus(try s.restoreList())
                let ids = Array(Set(snapshot.flatMap { $0.assets.filter { $0.state != .downloaded }.map { $0.id } }))
                for chunk in ElvisCatalog.queryChunks(ids) {
                    let d = try c.search("id:(" + chunk.joined(separator: " OR ") + ")", start: 0, num: chunk.count, fields: [field])
                    for h in d["hits"] as? [[String: Any]] ?? [] {
                        archived[ElvisClient.str(h["id"])] = ElvisCatalog.isArchivedValue((h["metadata"] as? [String: Any])?[field])
                    }
                }
                for ji in updated.indices {
                    var e: Int32 = 0
                    let reachable = Sys.statInfo(updated[ji].dest, &e)?.isDirectory == true
                    for ai in updated[ji].assets.indices {
                        let a = updated[ji].assets[ai]
                        guard a.state != .downloaded, let isArch = archived[a.id] else { continue }
                        let n = RestoreRules.next(a, status: statuses[a.id], archived: isArch, destReachable: reachable)
                        updated[ji].assets[ai].state = n.state
                        updated[ji].assets[ai].seenBack = n.seenBack
                        if n.download {
                            let dest = updated[ji].dest
                            do {
                                _ = try c.downloadOriginal(id: a.id, archivedField: field, deliver: { file, name, sz in
                                    try App.ops.receiveDownload(file, into: dest, name: name, expectedSize: sz)
                                })
                                updated[ji].assets[ai].state = .downloaded
                                updated[ji].assets[ai].note = ""
                                Log.shared?.info("LTO: a restored asset was downloaded")
                            } catch {
                                let m = ElvisTransfer.message(error)
                                // archived again in the meantime: back on tape; anything else: failed (Try Again)
                                updated[ji].assets[ai].state = (error as? ElvisError)?.kind == .blocked && m.contains("archived") ? .backOnTape : .failed
                                updated[ji].assets[ai].note = m
                            }
                        }
                    }
                }
            } catch let e as ArchiveError { problem = e.message + " Watching again in a minute." } catch { problem = ElvisTransfer.message(error) + " Watching again in a minute." }
            DispatchQueue.main.async {
                guard let me = self else { return }
                me.busy = false
                me.lastProblem = problem
                if problem.isEmpty {
                    // keep what the user changed meanwhile (a new folder, a dismissal): only the assets' states are taken
                    for u in updated {
                        guard let i = me.jobs.firstIndex(where: { $0.id == u.id }) else { continue }
                        for a in u.assets {
                            guard let k = me.jobs[i].assets.firstIndex(where: { $0.id == a.id }) else { continue }
                            if me.jobs[i].dest != u.dest && a.state == .destinationMissing { continue }
                            me.jobs[i].assets[k].state = a.state
                            me.jobs[i].assets[k].seenBack = a.seenBack
                            me.jobs[i].assets[k].note = a.note
                        }
                    }
                    me.save()
                } else {
                    NotificationCenter.default.post(name: RestoreDownloads.changed, object: nil)
                }
                if !me.jobs.contains(where: { $0.active }) { me.timer?.invalidate(); me.timer = nil }
            }
        }
    }
}

/// One restore-and-download job in Transfers: what is waiting, what came back, what needs a hand.
final class RestoreJobRow: NSView {
    let jobID: String
    private let title = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let buttons = NSStackView()

    init(_ j: RestoreDownload) {
        jobID = j.id
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 70))
        let tm = ThemeManager.shared
        title.font = tm.smallBoldFont
        title.textColor = tm.text
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.font = NSFont.systemFont(ofSize: 10)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        buttons.orientation = .horizontal
        buttons.spacing = 4
        for v in [title, status, buttons] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(equalTo: trailingAnchor),
            status.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            status.leadingAnchor.constraint(equalTo: leadingAnchor),
            status.trailingAnchor.constraint(equalTo: trailingAnchor),
            buttons.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 4),
            buttons.leadingAnchor.constraint(equalTo: leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForDraggedTypes([.fileURL])
        refresh(j)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ t: String, _ sel: Selector) -> NSButton {
        let b = NSButton(title: t, target: self, action: sel)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    func refresh(_ j: RestoreDownload) {
        let tm = ThemeManager.shared
        title.stringValue = "Restore + download \u{2192} " + Paths.lastComponent(j.dest)
        var parts: [String] = []
        let d = j.count(.downloaded), w = j.count(.waiting), t = j.count(.tapeNotIn)
        let m = j.count(.destinationMissing), b = j.count(.backOnTape), f = j.count(.failed)
        if d > 0 { parts.append("\(d) downloaded") }
        if w > 0 { parts.append("\(w) waiting for tape") }
        if t > 0 { parts.append("\(t) missing media - waiting for the archive person to put the tape in") }
        if m > 0 { parts.append("\(m) back, but \(j.dest) can't be reached - choose another folder or drop one here (a share that comes back is used again by itself)") }
        if b > 0 { parts.append("\(b) went back to tape before they could be downloaded") }
        if f > 0 { parts.append("\(f) failed to download") }
        let problem = RestoreDownloads.shared.lastProblem
        if !problem.isEmpty && j.active { parts.append(problem) }
        status.stringValue = parts.joined(separator: "  \u{00B7}  ")
        status.textColor = b > 0 || f > 0 ? NSColor.systemRed : (m > 0 ? NSColor.systemOrange : tm.secondaryText)
        alphaValue = Date().timeIntervalSince1970 - j.created > 24 * 3600 ? 0.6 : 1          // a day old: dimmed
        for v in buttons.arrangedSubviews { buttons.removeArrangedSubview(v); v.removeFromSuperview() }
        if m > 0 { buttons.addArrangedSubview(button("Choose Folder\u{2026}", #selector(chooseFolder(_:)))) }
        if b > 0 { buttons.addArrangedSubview(button("Request Restore Again", #selector(restoreAgain(_:)))) }
        if f > 0 { buttons.addArrangedSubview(button("Try Again", #selector(tryAgain(_:)))) }
        buttons.addArrangedSubview(button("Details\u{2026}", #selector(details(_:))))
        buttons.addArrangedSubview(button(j.active ? "Stop Watching" : "Dismiss", #selector(dismiss(_:))))
    }

    private var job: RestoreDownload? { return RestoreDownloads.shared.jobs.first { $0.id == jobID } }

    @objc private func chooseFolder(_ sender: Any?) {
        guard let dir = FolderChooser.choose(title: "Download Restored Assets", prompt: "Download Here", start: nil,
                                             message: "Where the restored assets of this job go now.") else { return }
        RestoreDownloads.shared.setDestination(jobID, dir)
    }

    @objc private func restoreAgain(_ sender: Any?) { RestoreDownloads.shared.restoreAgain(jobID, window: window) }
    @objc private func tryAgain(_ sender: Any?) { RestoreDownloads.shared.retryFailed(jobID) }

    @objc private func details(_ sender: Any?) {
        guard let j = job else { return }
        let names: [(RestoreDownload.State, String)] = [(.downloaded, "Downloaded"), (.waiting, "Waiting for tape"), (.tapeNotIn, "Tape not in the machine"),
                                                        (.destinationMissing, "Back - the folder can't be reached"), (.backOnTape, "Back on tape again"), (.failed, "Failed")]
        var lines = ["Into: \(j.dest)"]
        for (st, label) in names {
            let l = j.assets.filter { $0.state == st }
            if l.isEmpty { continue }
            lines.append("\(label) (\(l.count)):")
            lines += l.prefix(30).map { "   " + $0.name + ($0.note.isEmpty ? "" : " - " + $0.note) }
            if l.count > 30 { lines.append("   \u{2026} and \(l.count - 30) more") }
        }
        ElvisTransfer.tell("Restore + download", lines.joined(separator: "\n"))
    }

    @objc private func dismiss(_ sender: Any?) {
        guard let j = job else { return }
        if j.active {
            guard ElvisTransfer.confirm("Stop watching these restores?",
                                        ["What is still waiting won't be downloaded by PhotoLab.",
                                         "Restores already asked for go on at the tape side (they can't be stopped)."], go: "Stop Watching", window: window) != nil else { return }
        }
        RestoreDownloads.shared.dismiss(jobID)
    }

    // A folder dropped on the row: the new destination.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return folder(sender) != nil ? .copy : [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let f = folder(sender) else { return false }
        RestoreDownloads.shared.setDestination(jobID, f)
        return true
    }
    private func folder(_ s: NSDraggingInfo) -> String? {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard urls.count == 1 else { return nil }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &isDir) && isDir.boolValue ? urls[0].path : nil
    }
}

// MARK: - The LTO tool

final class ElvisLTOTool: NSObject, ElvisTool, NSTableViewDataSource, NSTableViewDelegate {
    let view: NSView = FillView()
    private weak var pane: BrowserPane?
    private let selLabel = NSTextField(wrappingLabelWithString: "")
    private let restoreButton = NSButton(title: "Restore from Tape\u{2026}", target: nil, action: nil)
    private let state = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private var rows: [RestoreEntry] = []
    private var timer: Timer?
    private var asking = false
    /// alpha.151 (user): the tape library's queue, every 10 seconds while the tool shows
    private let tapeState = NSTextField(wrappingLabelWithString: "")
    private let tapeText = NSTextField(wrappingLabelWithString: "")
    private var tapeTimer: Timer?
    private var askingTapes = false

    override init() {
        super.init()
        let tm = ThemeManager.shared
        for l in [selLabel, state] { l.font = NSFont.systemFont(ofSize: 11); l.textColor = tm.secondaryText; l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        restoreButton.bezelStyle = .rounded
        restoreButton.controlSize = .small
        restoreButton.target = self
        restoreButton.action = #selector(restoreClicked(_:))
        for (id, title, w) in [("st", "", 18), ("id", "Elvis ID", 150), ("user", "User", 80), ("when", "Changed", 110)] as [(String, String, Int)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = CGFloat(w)
            table.addTableColumn(c)
        }
        table.rowHeight = 18
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(find(_:))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = table
        for l in [tapeState, tapeText] { l.font = NSFont.systemFont(ofSize: 10); l.textColor = tm.secondaryText; l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        tapeState.font = NSFont.boldSystemFont(ofSize: 10)
        tapeText.maximumNumberOfLines = 8
        for v in [selLabel, restoreButton, tapeState, tapeText, state, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            selLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            selLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            selLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            restoreButton.topAnchor.constraint(equalTo: selLabel.bottomAnchor, constant: 6),
            restoreButton.leadingAnchor.constraint(equalTo: selLabel.leadingAnchor),
            tapeState.topAnchor.constraint(equalTo: restoreButton.bottomAnchor, constant: 8),
            tapeState.leadingAnchor.constraint(equalTo: selLabel.leadingAnchor),
            tapeState.trailingAnchor.constraint(equalTo: selLabel.trailingAnchor),
            tapeText.topAnchor.constraint(equalTo: tapeState.bottomAnchor, constant: 2),
            tapeText.leadingAnchor.constraint(equalTo: selLabel.leadingAnchor),
            tapeText.trailingAnchor.constraint(equalTo: selLabel.trailingAnchor),
            state.topAnchor.constraint(equalTo: tapeText.bottomAnchor, constant: 8),
            state.leadingAnchor.constraint(equalTo: selLabel.leadingAnchor),
            state.trailingAnchor.constraint(equalTo: selLabel.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: state.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.poll() }
        tapeTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.pollTapes() }
        poll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.pollTapes() }
    }

    deinit { timer?.invalidate(); tapeTimer?.invalidate() }

    /// Every 10 seconds while the tool shows (user: no more - a busy machine): what the tape library is doing.
    private func pollTapes() {
        guard view.window != nil, !askingTapes else { return }
        let addr = Elvis.tapeLibraryAddress
        guard Elvis.ltoEnabled, !addr.isEmpty else {
            tapeState.stringValue = Elvis.ltoEnabled ? "Tape library: no address (Settings > Elvis)." : ""
            tapeText.stringValue = ""
            return
        }
        askingTapes = true
        let restores = rows
        Elvis.queue.async { [weak self] in
            var jobs: [TapeJob] = []
            var problem = ""
            do { jobs = try TapeQueue.fetch(addr) } catch let e as ArchiveError { problem = e.message } catch { problem = "\(error)" }
            DispatchQueue.main.async {
                guard let me = self else { return }
                me.askingTapes = false
                if !problem.isEmpty {
                    me.tapeState.stringValue = "Tape library: " + problem
                    me.tapeState.textColor = .systemRed
                    me.tapeText.stringValue = ""
                    return
                }
                me.tapeState.textColor = ThemeManager.shared.secondaryText
                me.tapeState.stringValue = jobs.isEmpty ? "Tape library: nothing in its queue." : "Tape library: \(jobs.count) job\(jobs.count == 1 ? "" : "s") in its queue"
                me.tapeText.attributedStringValue = ElvisLTOTool.describe(jobs, restores)
            }
        }
    }

    /// One line a job: state, place in the queue, tape, files and data copied, time, who waits on it.
    static func describe(_ jobs: [TapeJob], _ restores: [RestoreEntry]) -> NSAttributedString {
        let tm = ThemeManager.shared
        let out = NSMutableAttributedString()
        func size(_ d: Double?) -> String { return d.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "?" }
        for (n, j) in jobs.prefix(12).enumerated() {
            var parts = [j.state.isEmpty ? "?" : j.state]
            if !j.position.isEmpty { parts.append("#" + j.position) }
            if !j.requestType.isEmpty { parts.append(j.requestType) }
            if !j.media.isEmpty { parts.append("tape " + j.media) }
            if let t = j.totalFiles { parts.append("\(j.filesCopied ?? 0)/\(t) files" + ((j.filesFailed ?? 0) > 0 ? " (\(j.filesFailed ?? 0) failed)" : "")) }
            if j.totalData != nil || j.dataCopied != nil { parts.append(size(j.dataCopied) + " of " + size(j.totalData)) }
            if !j.runTime.isEmpty { parts.append(j.runTime) }
            let who = j.users(restores)
            if !who.isEmpty { parts.append(who.joined(separator: ", ")) }
            let color: NSColor = j.state == "COPY" ? .systemGreen : (j.state == "QUEUE" || j.state == "READY" ? tm.secondaryText : .systemOrange)
            out.append(NSAttributedString(string: (n > 0 ? "\n" : "") + parts.joined(separator: "  \u{00B7}  "),
                                          attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: color]))
        }
        if jobs.count > 12 { out.append(NSAttributedString(string: "\n\u{2026} and \(jobs.count - 12) more", attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: tm.secondaryText])) }
        return out
    }

    private var archivedSelected: [FileEntry] {
        return ElvisTools.selected(in: pane).entries.filter { ElvisCatalog.shared.ref($0.path)?.archived == true }
    }

    func follow(_ p: BrowserPane?) {
        pane = p
        let all = ElvisTools.selected(in: p).entries
        let arch = archivedSelected
        if all.isEmpty { selLabel.stringValue = "Select archived assets (\u{1F4FC}) to restore them from tape." }
        else { selLabel.stringValue = "\(all.count) selected, \(arch.count) archived (\u{1F4FC})." }
        restoreButton.isEnabled = !arch.isEmpty && Elvis.archiveService().service != nil
        restoreButton.title = arch.isEmpty ? "Restore from Tape\u{2026}" : "Restore \(arch.count) from Tape\u{2026}"
    }

    @objc private func restoreClicked(_ sender: Any?) {
        let arch = archivedSelected
        let refs = arch.compactMap { ElvisCatalog.shared.ref($0.path) }
        guard !refs.isEmpty else { return }
        ElvisRestore.request(refs.map { $0.id }, names: arch.map { $0.name }, window: view.window) { [weak self] _ in self?.poll() }
    }

    /// Every 5 seconds while the tool shows: the restore list (never on the main thread; never hangs).
    private func poll() {
        guard view.window != nil, !asking else { return }
        let (svc, why) = Elvis.archiveService()
        guard let s = svc else { state.stringValue = why; rows = []; table.reloadData(); return }
        asking = true
        Elvis.queue.async { [weak self] in
            var list: [RestoreEntry] = []
            var problem = ""
            do { list = try s.restoreList() } catch let e as ArchiveError { problem = e.message + " No restores now." } catch { problem = "\(error)" }
            DispatchQueue.main.async {
                guard let me = self else { return }
                me.asking = false
                if !problem.isEmpty { me.state.stringValue = problem; me.state.textColor = .systemRed; return }
                me.rows = Array(list.prefix(200))
                let mine = list.filter { $0.user == Elvis.restoreUser && ($0.status ?? 0) != 1 }.count
                me.state.stringValue = "Restore list (newest first): \(list.filter { ($0.status ?? 0) == 0 }.count) submitted, \(list.filter { ($0.status ?? 0) > 1 }.count) missing media / no media (waiting for the archive person)\(mine > 0 ? " - \(mine) of yours" : ""). Double-click one to find it."
                me.state.textColor = ThemeManager.shared.secondaryText
                me.table.reloadData()
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn?.identifier.rawValue, row < rows.count else { return nil }
        let e = rows[row]
        let tm = ThemeManager.shared
        let t = NSTextField(labelWithString: "")
        t.font = e.user == Elvis.restoreUser ? NSFont.boldSystemFont(ofSize: 10) : NSFont.systemFont(ofSize: 10)
        t.textColor = tm.text
        t.lineBreakMode = .byTruncatingMiddle
        switch col {
        case "st":
            let s = e.status ?? 0
            t.stringValue = "\u{25CF}"
            t.textColor = s == 1 ? .systemGreen : (s == 0 ? tm.secondaryText : .systemRed)
            t.toolTip = RestoreEntry.label(e.status) + (s > 1 ? " - waiting for the archive person to put the tape in" : "")
        case "id": t.stringValue = e.elvisID
        case "user": t.stringValue = e.user
        default:
            let secs = e.modified > 1e11 ? e.modified / 1000 : e.modified
            t.stringValue = secs > 0 ? DisplayDate.minute(secs) : ""
        }
        return t
    }

    /// Double-click: the asset, found in all of Elvis, in the pane.
    @objc private func find(_ sender: Any?) {
        let r = table.clickedRow
        guard r >= 0, r < rows.count, let p = pane, ElvisClient.isAssetID(rows[r].elvisID) else { return }
        var q = SearchQuery()
        q.text = "id:" + rows[r].elvisID
        p.startElvisSearch(q, everywhere: true)
    }
}
