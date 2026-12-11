// Updater.swift  (PhotoLab alpha.108, user)
// PhotoLab updates itself from a folder on a share - no update server, no download from the internet.
//
// The user downloads the CI build's update artifact "PhotoLab-<version>" (GitHub hands it over as
// PhotoLab-<version>.zip, a zip around our zip; alpha.116) and drops it as it is in <update path>/PhotoLabApp (Settings > Updates; one path for the lab, in the repo by the
// user's choice). Every PhotoLab looks in that folder once a minute (one folder listing on a background
// queue; nothing when the share is not mounted - the folder is never made), and when a newer version has
// settled there (same size and date at two looks) it shows ONE toast and a badge in every pane's status bar.
// Update Now (toast or badge):
//   1. waits for nothing - it refuses while an ingest, the Copy Queue or background metadata writes run;
//   2. copies the zip into PhotoLab's own folder (copyVerified), unpacks it (ditto), and checks the app:
//      its bundle id, the version its file name promised, newer than this one, this Mac's macOS meets its
//      minimum, and its code signature is valid (codesign --verify --strict);
//   3. copies it next to the running app as ".PhotoLab-update.app" (AppFiles.stageAppUpdate) and quits;
//   4. at quit (applicationWillTerminate, after the plugins and the Dock helper have stopped) the old app
//      goes to the Trash and the new one is renamed into its place (AppFiles.swapAppUpdate; put back if the
//      rename fails), with a journal note; then a small /bin/sh waits for this process to end and opens the
//      new PhotoLab.
// Plugins: the ones built in this repository are inside the app and update at its next start
// (PluginStore.updateFromApp, alpha.67); others are removed and added again by hand.
// Only newer versions are offered: to go back, the user installs an older build by hand.
// No real signature pinning yet (ad-hoc builds): see docs/BACKLOG.md "Stable code signing".

import AppKit

final class Updater: NSObject {
    static let shared = Updater()
    static let changed = Notification.Name("PhotoLabUpdaterChanged")

    // MARK: Settings

    private static let rootKey = "updates.root"
    static var root: String {
        get {
            let s = UserDefaults.standard.string(forKey: rootKey) ?? ""
            return s.isEmpty ? UpdateDrop.defaultRoot : s
        }
        set {
            var s = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
            if s.isEmpty || s == UpdateDrop.defaultRoot { UserDefaults.standard.removeObject(forKey: rootKey) }
            else { UserDefaults.standard.set(s, forKey: rootKey) }
        }
    }

    // MARK: State (main thread)

    enum State {
        case idle
        case available(name: String, version: AppVersion)
        case preparing(version: AppVersion)
        case ready(version: AppVersion)
        case failed(version: AppVersion, why: String)
    }

    private(set) var state = State.idle
    /// What the last look found, for Settings (main thread).
    private(set) var lastLook = "Not looked yet."
    private(set) var lastLookAt: Date?

    let current: AppVersion = AppVersion(App.version) ?? AppVersion("0.0.0")!
    private let queue = DispatchQueue(label: "photolab.updater", qos: .utility)
    private var looking = false
    private var timer: Timer?
    private var seen: UpdateDrop.Seen?
    private var toastedVersion: String?
    private var relaunchAfterQuit = false
    private var quitAskedAt: Date?

    private var bundle: String { return Bundle.main.bundlePath }
    private var updatesDir: String { return Paths.join(App.files.supportDir, "Updates") }
    private var journalPath: String { return Paths.join(App.files.journalsDir, "app-update.json") }

    var availableVersion: AppVersion? {
        switch state {
        case .available(_, let v), .preparing(let v), .ready(let v), .failed(let v, _): return v
        case .idle: return nil
        }
    }

    /// At launch (not in the command-line self-tests).
    func start() {
        App.files.ownBundle = bundle
        finishJournal()
        queue.async { [weak self] in
            guard let s = self else { return }
            if let why = App.files.discardAppUpdate(bundle: s.bundle) { App.log.warn("W-UPDATE-1 \(why)") }
            s.clearUpdatesDir()
        }
        if bundle.contains("/AppTranslocation/") {
            App.log.warn("W-UPDATE-2 PhotoLab runs from a read-only copy (moved by macOS): updates cannot be installed until it is moved to Applications")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.look() }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.look() }
    }

    private func changed() {
        NotificationCenter.default.post(name: Updater.changed, object: self)
    }

    // MARK: Looking (once a minute)

    /// One look at the drop folder, off the main thread. Skipped while the last one is still running
    /// (a share that stopped answering holds one background thread, never the window).
    func look() {
        if looking { return }
        if case .preparing = state { return }
        if case .ready = state { return }
        looking = true
        let folder = UpdateDrop.folder(root: Updater.root)
        let cur = current
        queue.async { [weak self] in
            var e: Int32 = 0
            var found: (name: String, version: AppVersion)?
            var info: UpdateDrop.Seen?
            var note: String
            if let fi = Sys.statInfo(folder, &e), fi.isDirectory {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                found = UpdateDrop.newest(names, newerThan: cur)
                if let f = found, let st = Sys.statInfo(Paths.join(folder, f.name), &e), st.isRegular {
                    info = UpdateDrop.Seen(name: f.name, size: st.size, modified: st.modified)
                    note = "Found \(f.version.text)."
                } else if found != nil {
                    found = nil
                    note = "The newest file there could not be read."
                } else {
                    note = "Up to date (nothing newer than \(cur.text) in the folder)."
                }
            } else {
                note = "The folder is not there (share not connected?)."
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.looking = false
                s.lastLook = note
                s.lastLookAt = Date()
                s.lookDone(found, info)
            }
        }
    }

    private func lookDone(_ found: (name: String, version: AppVersion)?, _ info: UpdateDrop.Seen?) {
        if case .preparing = state { return }
        if case .ready = state { return }
        guard let f = found, let now = info else {
            seen = nil
            if case .idle = state {} else {
                // The file was taken away: no update to offer any more.
                if case .failed = state {} else { App.log.info("UPDATE the offered update is gone from the folder") }
                state = .idle
            }
            changed()
            return
        }
        let settled = UpdateDrop.isSettled(previous: seen, now: now)
        seen = now
        if !settled {
            lastLook = "Found \(f.version.text) - waiting until it has finished copying to the share."
            changed()
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.look() }
            return
        }
        if case .failed(let v, _) = state, v == f.version { changed(); return }   // shown until another version comes
        if case .available(let n, let v) = state, v == f.version, n == f.name { changed(); return }
        state = .available(name: f.name, version: f.version)
        App.log.info("UPDATE \(f.version.text) is available (this PhotoLab: \(current.text))")
        changed()
        if toastedVersion != f.version.text {
            toastedVersion = f.version.text
            UpdateToast.shared.show(f.version, current: current)
        }
    }

    // MARK: Update Now

    /// From the toast, the badge or Settings.
    func updateNow() {
        UpdateToast.shared.hide()
        if case .ready = state {
            if let busy = busyReason() { tellBusy(busy, ready: true); return }      // Review #12 (alpha.124)
            quitForUpdate()
            return
        }
        guard case .available(let name, let version) = state else {
            if case .failed(let v, _) = state, let n = seen?.name { state = .available(name: n, version: v); updateNow() }
            return
        }
        if let busy = busyReason() { tellBusy(busy, ready: false); return }
        if bundle.contains("/AppTranslocation/") {
            fail(version, "PhotoLab runs from a read-only copy. Move PhotoLab to the Applications folder (Finder), open it from there, then update.")
            return
        }
        state = .preparing(version: version)
        changed()
        App.log.info("UPDATE preparing \(version.text)")
        let src = Paths.join(UpdateDrop.folder(root: Updater.root), name)
        queue.async { [weak self] in
            guard let s = self else { return }
            let why = s.prepare(src, version)
            DispatchQueue.main.async {
                if let w = why { s.fail(version, w); return }
                s.state = .ready(version: version)
                s.changed()
                // Review #12 (alpha.124): an ingest or a queued copy may have started while it was made ready.
                if let busy = s.busyReason() {
                    App.log.info("UPDATE \(version.text) is ready; not quitting now (busy)")
                    s.tellBusy(busy, ready: true)
                    return
                }
                App.log.info("UPDATE \(version.text) is ready; quitting to install it")
                s.quitForUpdate()
            }
        }
    }

    /// Something is running that a quit would stop (an ingest, a queued copy).
    private func tellBusy(_ busy: String, ready: Bool) {
        let a = ThemedAlert()
        a.messageText = "PhotoLab can't update right now"
        a.informativeText = ready ? "\(busy) The update is ready: it is installed when PhotoLab quits, or click Update Now again when that has finished."
                                  : "\(busy) Update again when it has finished. Nothing was changed."
        a.addButton(withTitle: "OK")
        _ = a.runModal()
    }

    private func busyReason() -> String? {
        if IngestManager.shared.jobs.contains(where: { $0.active }) { return "An ingest is running." }
        if CopyQueueManager.shared.isRunning { return "The Copy Queue is copying." }
        if BackgroundMetaWriter.shared.isBusy { return "Metadata is still being written." }
        // alpha.157 (user): no update while anything copies, moves, deletes or uploads.
        if CopiesCenter.shared.activeCount > 0 { return "A copy or move is running." }
        if ElvisJobs.shared.jobs.contains(where: { !$0.state.finished }) { return "An Elvis upload or download is running." }
        if let r = PluginActivity.reason() { return r }
        return nil
    }

    private func fail(_ v: AppVersion, _ why: String) {
        App.log.error("E-UPDATE-1 \(v.text) not installed: \(why)")
        state = .failed(version: v, why: why)
        changed()
        clearUpdatesDirLater()
        let a = ThemedAlert()
        a.messageText = "PhotoLab \(v.text) was not installed"
        a.informativeText = "\(why)\n\nThis PhotoLab (\(current.text)) is unchanged."
        a.addButton(withTitle: "OK")
        _ = a.runModal()
    }

    /// Background queue: copy, unpack, check, put next to the running app. Nil when ready, else why not.
    private func prepare(_ src: String, _ version: AppVersion) -> String? {
        clearUpdatesDir()
        let dir = updatesDir
        guard App.files.makeDir(dir) else { return "PhotoLab's own folder could not be written." }
        let zip: String
        do {
            zip = try App.ops.copyVerified(src, to: Paths.join(dir, Paths.lastComponent(src)))
        } catch {
            return "The update file could not be copied from the share (\((error as? FileOpError)?.code ?? "E-COPY"))."
        }
        // alpha.116: GitHub's download is a zip around our zip - unpack at most two levels.
        var archive = zip
        var app = ""
        for level in 1...2 {
            let unpacked = Paths.join(dir, "unpacked\(level)")
            guard App.files.unzipToOwned(archive, into: unpacked) else { return "The update file could not be unpacked (is it the whole download?)." }
            let names = App.files.list(unpacked)
            switch UpdateDrop.inside(names) {
            case .app(let n): app = Paths.join(unpacked, n)
            case .zip(let n) where level == 1: archive = Paths.join(unpacked, n)
            default:
                App.log.warn("W-UPDATE-4 update file level \(level) holds \(names.count) items, no single app")
                return "The update file does not hold one PhotoLab app (download the PhotoLab-<version> artifact again and drop it as it is)."
            }
            if !app.isEmpty { break }
        }
        guard !app.isEmpty else { return "The update file does not hold one PhotoLab app." }
        if let why = check(app, version) { return why }
        App.files.clearQuarantine(app)
        if let why = App.files.stageAppUpdate(app, bundle: bundle) { return "Could not finish: " + why + "." }
        if let sib = App.files.updateSibling(of: bundle), !Updater.signatureValid(sib) {
            _ = App.files.discardAppUpdate(bundle: bundle)
            return "The copy next to PhotoLab did not pass the signature check."
        }
        clearUpdatesDir()
        return nil
    }

    /// The new app is PhotoLab, the promised version, newer, runs on this Mac and is signed intact.
    private func check(_ app: String, _ version: AppVersion) -> String? {
        guard let info = NSDictionary(contentsOfFile: Paths.join(app, "Contents/Info.plist")) as? [String: Any] else {
            return "The app in the update file has no Info.plist."
        }
        guard (info["CFBundleIdentifier"] as? String) == Bundle.main.bundleIdentifier else { return "The update file does not hold PhotoLab." }
        guard let vs = info["CFBundleShortVersionString"] as? String, let v = AppVersion(vs), v == version else {
            return "The app inside is not the version its file name says (\(version.text))."
        }
        guard current < v else { return "The app inside is not newer than this PhotoLab." }
        #if arch(arm64)
        let archKey = "arm64"
        #else
        let archKey = "x86_64"
        #endif
        let byArch = info["LSMinimumSystemVersionByArchitecture"] as? [String: Any]
        let minText = (byArch?[archKey] as? String) ?? (info["LSMinimumSystemVersion"] as? String) ?? "10.13"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        if let m = UpdateDrop.systemVersion(minText),
            !UpdateDrop.systemMeets((os.majorVersion, os.minorVersion, os.patchVersion), minimum: m) {
            return "This build needs macOS \(minText) or newer; this Mac has \(os.majorVersion).\(os.minorVersion). Use the build for older Macs."
        }
        guard Updater.signatureValid(app) else { return "The app's code signature is damaged (an incomplete or changed copy)." }
        return nil
    }

    static func signatureValid(_ app: String) -> Bool {
        let p = Process()
        p.launchPath = "/usr/bin/codesign"
        p.arguments = ["--verify", "--strict", app]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.launch()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private func clearUpdatesDir() {
        let dir = updatesDir
        for n in App.files.list(dir) { App.files.removeOwned(Paths.join(dir, n)) }
    }

    private func clearUpdatesDirLater() {
        queue.async { [weak self] in self?.clearUpdatesDir() }
    }

    // MARK: Quitting and installing

    private func quitForUpdate() {
        relaunchAfterQuit = true
        quitAskedAt = Date()
        NSApp.terminate(nil)
        // Still here after a while: the quit was cancelled (Keep Running, an unsaved window). The update
        // stays ready; it is installed at the next quit, and Update Now quits again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let s = self, let t = s.quitAskedAt, Date().timeIntervalSince(t) >= 29 else { return }
            s.relaunchAfterQuit = false
            s.quitAskedAt = nil
            App.log.info("UPDATE the quit was cancelled: the update is installed at the next quit")
            s.changed()
        }
    }

    /// applicationWillTerminate: a staged update replaces this PhotoLab (also at an ordinary quit after a
    /// cancelled one); after Update Now the new one is opened.
    func installAtQuit() {
        guard case .ready(let version) = state else { return }
        let j = "{\"op\":\"app-update\",\"version\":\"\(version.text)\",\"started\":\(Int(Date().timeIntervalSince1970))}\n"
        _ = App.files.writeText(j, to: journalPath)
        let r = App.files.swapAppUpdate(bundle: bundle)
        if let why = r.error {
            App.log.error("E-UPDATE-2 \(version.text) not installed at quit: \(why)")
            var e: Int32 = 0
            if Sys.lstatInfo(bundle, &e) != nil {
                // The old PhotoLab is in its place: the staged copy is not needed.
                _ = App.files.discardAppUpdate(bundle: bundle)
                App.files.removeOwned(journalPath)
            } else {
                // Review #11 (alpha.124): no PhotoLab in its place - nothing more is removed: the new copy stays
                // beside it and the old one in the Trash (Put Back), and the note stays.
                App.log.error("E-UPDATE-3 no PhotoLab in its place after the failed swap; the new copy (\(AppFiles.updateSiblingName)) and the old one (in the Trash) are both kept")
            }
            return
        }
        App.files.removeOwned(journalPath)
        App.log.info("UPDATE installed \(version.text) (the old PhotoLab is in the Trash)")
        guard relaunchAfterQuit else { return }
        let p = Process()
        p.launchPath = "/bin/sh"
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /bin/sleep 0.5; /usr/bin/open \"$2\"",
                       "sh", String(ProcessInfo.processInfo.processIdentifier), bundle]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.launch()
    }

    /// At start: a journal note left by a quit that stopped in the middle of the swap.
    private func finishJournal() {
        guard Sys.exists(journalPath) else { return }
        var e: Int32 = 0
        if Sys.statInfo(bundle, &e) != nil {
            App.log.warn("W-UPDATE-3 the last update stopped during the swap; this PhotoLab (\(current.text)) is complete")
        }
        App.files.removeOwned(journalPath)
    }

    // MARK: Words for the badge and Settings

    var statusLine: String {
        switch state {
        case .idle: return lastLook
        case .available(_, let v): return "PhotoLab \(v.text) is available."
        case .preparing(let v): return "Getting PhotoLab \(v.text) ready\u{2026}"
        case .ready(let v): return "PhotoLab \(v.text) is installed when PhotoLab quits."
        case .failed(let v, let why): return "PhotoLab \(v.text) was not installed: \(why)"
        }
    }
}

// MARK: - The toast (once per new version)

final class UpdateToast: NSObject {
    static let shared = UpdateToast()
    static let showFor: TimeInterval = 90
    private var panel: NSPanel?
    private let title = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private var hideTimer: Timer?

    private func build() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 110),
                        styleMask: [.titled, .utilityWindow, .nonactivatingPanel, .hudWindow], backing: .buffered, defer: false)
        p.title = "PhotoLab Update"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.level = CommToast.level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = p.contentView!
        title.font = NSFont.boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingTail
        body.font = NSFont.systemFont(ofSize: 11)
        body.textColor = .secondaryLabelColor
        let now = NSButton(title: "Update Now", target: self, action: #selector(updateNow(_:)))
        let later = NSButton(title: "Dismiss", target: self, action: #selector(dismiss(_:)))
        for b in [now, later] { b.controlSize = .small; b.bezelStyle = .rounded }
        for x in [title, body, now, later] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        title.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 360),
            title.topAnchor.constraint(equalTo: v.topAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            title.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            now.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 8),
            now.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            now.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -8),
            later.centerYAnchor.constraint(equalTo: now.centerYAnchor),
            later.trailingAnchor.constraint(equalTo: now.leadingAnchor, constant: -6),
        ])
        return p
    }

    func show(_ v: AppVersion, current: AppVersion) {
        if panel == nil { panel = build() }
        guard let p = panel else { return }
        title.stringValue = "PhotoLab \(v.text) is available"
        body.stringValue = "You have \(current.text). Update Now quits PhotoLab, installs the new one and opens it again. Later: the Update button in the status bar."
        p.layoutIfNeeded()
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        // Under a Comm toast, if one is showing (both sit at the top right).
        p.setFrameOrigin(NSPoint(x: screen.maxX - p.frame.width - 16, y: screen.maxY - p.frame.height - 16 - 130))
        p.orderFrontRegardless()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: UpdateToast.showFor, repeats: false) { [weak self] _ in self?.hide() }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        panel?.orderOut(nil)
    }

    @objc private func updateNow(_ sender: Any?) { hide(); Updater.shared.updateNow() }
    @objc private func dismiss(_ sender: Any?) { hide() }
}

// MARK: - The badge in each pane's status bar

final class UpdateBadge: NSButton {
    private var observer: NSObjectProtocol?

    convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 80, height: 16))
        isBordered = false
        setButtonType(.momentaryChange)
        font = NSFont.boldSystemFont(ofSize: 11)
        target = self
        action = #selector(clicked(_:))
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.required, for: .horizontal)
        observer = NotificationCenter.default.addObserver(forName: Updater.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    func refresh() {
        let u = Updater.shared
        var text = ""
        switch u.state {
        case .idle: text = ""
        case .available(_, let v): text = "\u{2191} Update to \(v.text)"
        case .preparing: text = "Updating\u{2026}"
        case .ready: text = "\u{2191} Update ready (quit)"
        case .failed(let v, _): text = "\u{26A0} Update \(v.text)"
        }
        isHidden = text.isEmpty
        attributedTitle = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 11),
                                                                        .foregroundColor: ThemeManager.shared.accent])
        toolTip = u.statusLine
        if case .preparing = u.state { isEnabled = false } else { isEnabled = true }
    }

    @objc private func clicked(_ sender: Any?) {
        let u = Updater.shared
        guard let v = u.availableVersion else { return }
        if case .preparing = u.state { return }
        var info = "You have \(u.current.text). PhotoLab quits, installs the new version (the old one goes to the Trash) and opens again."
        if case .failed(_, let why) = u.state { info += "\n\nLast try: " + why }
        let a = ThemedAlert()
        a.messageText = "Update PhotoLab to \(v.text)?"
        a.informativeText = info
        a.addButton(withTitle: "Update Now")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn { u.updateNow() }
    }
}

// MARK: - Settings > Updates

final class UpdateSettingsController: NSObject, NSTextFieldDelegate {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 360))
    private let pathField = NSTextField(string: "")
    private let folderNote = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let updateButton = NSButton(title: "Update Now", target: nil, action: nil)
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        let intro = NSTextField(wrappingLabelWithString: "PhotoLab looks for a new version of itself once a minute in a folder on a share. To update every Mac: download the build's PhotoLab-<version> artifact (PhotoLab-<version>.zip) and drop it as it is in the PhotoLabApp folder there. Each PhotoLab then shows a note and an Update button in its status bar.")
        intro.widthAnchor.constraint(equalToConstant: 540).isActive = true
        let label = NSTextField(labelWithString: "Check for updates in:")
        pathField.placeholderString = UpdateDrop.defaultRoot
        pathField.target = self
        pathField.action = #selector(pathChanged(_:))
        pathField.delegate = self
        pathField.cell?.sendsActionOnEndEditing = true
        pathField.widthAnchor.constraint(equalToConstant: 360).isActive = true
        let reset = NSButton(title: "Reset to Default", target: self, action: #selector(resetPath(_:)))
        let row = NSStackView(views: [pathField, reset])
        row.orientation = .horizontal
        row.spacing = 8
        folderNote.font = NSFont.systemFont(ofSize: 11)
        folderNote.textColor = NSColor.secondaryLabelColor
        folderNote.widthAnchor.constraint(equalToConstant: 540).isActive = true
        let checkNow = NSButton(title: "Check Now", target: self, action: #selector(checkNow(_:)))
        updateButton.target = self
        updateButton.action = #selector(update(_:))
        let buttons = NSStackView(views: [checkNow, updateButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        status.widthAnchor.constraint(equalToConstant: 540).isActive = true
        let note = NSTextField(wrappingLabelWithString: "Only newer versions are offered. To go back to an older one, install it by hand (Finder: drag it to Applications). Plugins built with PhotoLab update with it; other plugins are removed and added again by hand.")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = NSColor.secondaryLabelColor
        note.widthAnchor.constraint(equalToConstant: 540).isActive = true
        let stack = NSStackView(views: [intro, label, row, folderNote, buttons, status, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: label)
        stack.setCustomSpacing(4, after: row)
        stack.setCustomSpacing(18, after: folderNote)
        stack.setCustomSpacing(18, after: status)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
        observer = NotificationCenter.default.addObserver(forName: Updater.changed, object: nil, queue: .main) { [weak self] _ in self?.refreshStatus() }
        refresh()
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    func refresh() {
        pathField.stringValue = Updater.root
        refreshStatus()
    }

    private func refreshStatus() {
        let u = Updater.shared
        folderNote.stringValue = "Looks in: \(UpdateDrop.folder(root: Updater.root))   (files named \(UpdateDrop.fileName(for: "<version>")))"
        var s = "This PhotoLab: \(u.current.text). " + u.statusLine
        if let t = u.lastLookAt {
            let f = DateFormatter()
            f.timeStyle = .medium
            f.dateStyle = .none
            s += "  (last look \(f.string(from: t)))"
        }
        status.stringValue = s
        if case .idle = u.state { updateButton.isEnabled = false }
        else if case .preparing = u.state { updateButton.isEnabled = false }
        else { updateButton.isEnabled = true }
    }

    @objc private func pathChanged(_ sender: Any?) {
        let before = Updater.root
        Updater.root = pathField.stringValue
        pathField.stringValue = Updater.root
        if Updater.root != before {
            App.log.info("UPDATE the update path was changed in Settings")
            Updater.shared.look()
        }
        refreshStatus()
    }

    @objc private func resetPath(_ sender: Any?) {
        pathField.stringValue = UpdateDrop.defaultRoot
        pathChanged(sender)
    }

    @objc private func checkNow(_ sender: Any?) {
        Updater.shared.look()
    }

    @objc private func update(_ sender: Any?) {
        Updater.shared.updateNow()
    }
}
