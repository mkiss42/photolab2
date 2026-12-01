// TQCPaperworkWindow.swift - Turnover QC plugin (alpha.59): the app's Paperwork tab as a window.
// Drop a job (or open it from a job's window): the ten job-system fields and the 3-star count, each
// with Copy; Generate paperwork fills the Turnover, Archive and Alert forms into one PDF (made here,
// saved by PhotoLab into Downloads); Add to Dashboard fills the tracking board's ADD NEW dialog in Chrome.

import AppKit

final class TQCPaperworkWindow: NSWindowController {
    private static var shared: TQCPaperworkWindow?

    static func show(loading path: String?) {
        let c = shared ?? TQCPaperworkWindow()
        shared = c
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        c.refreshTemplates()
        if let p = path { c.load(p) }
    }

    private let stack = NSStackView()
    private let pill = NSTextField(labelWithString: "")
    private let tplPath = NSTextField(labelWithString: "")
    private let tplDetail = NSTextField(wrappingLabelWithString: "")
    private var footerStack: NSStackView!
    private let drop = TQCDropView(frame: NSRect(x: 0, y: 0, width: 600, height: 70))
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let sourceLabel = NSTextField(labelWithString: "Drop a job to fill these in")
    private var valueLabels: [String: NSTextField] = [:]
    private var copyButtons: [String: NSButton] = [:]
    private var values: [String: String] = [:], clip: [String: String] = [:]
    private var genButton: NSButton!, clearButton: NSButton!, dashButton: NSButton!, bookButton: NSButton!
    private var openButton: NSButton!, revealButton: NSButton!
    private let resultLabel = NSTextField(wrappingLabelWithString: "")
    private var working = false, dashBusy = false
    private var job: [String: Any]?
    private var savedPath: String?

    private var tm: ThemeManager { return ThemeManager.shared }

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Turnover QC \u{2014} Paperwork"
        w.minSize = NSSize(width: 640, height: 600)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.appearance = tm.appearance
        build()
        if !w.setFrameUsingName("PhotoLabTQCPaperwork") { w.center() }
        _ = w.setFrameAutosaveName("PhotoLabTQCPaperwork")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: building

    private func label(_ text: String, size: CGFloat = 13, bold: Bool = false, color: NSColor? = nil, wrap: Bool = true) -> NSTextField {
        let t = wrap ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        t.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        t.textColor = color ?? tm.text
        if wrap { t.preferredMaxLayoutWidth = 680 }
        return t
    }

    private func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        if primary { b.keyEquivalent = "\r" }
        return b
    }

    private func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = spacing
        s.alignment = .centerY
        return s
    }

    private func add(_ v: NSView, gap: CGFloat = 10) {
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(gap, after: last) }
        stack.addArrangedSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        if v is NSTextField { v.widthAnchor.constraint(lessThanOrEqualToConstant: 700).isActive = true }
    }

    private func build() {
        guard let content = window?.contentView else { return }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)
        let doc = TQCPaperFlipped()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        // alpha.64 (user: "no Generate Paperwork button and no Add to Dashboard"): the action buttons live in a
        // bar fixed at the bottom of the window, always in view; the fields above it scroll.
        let footer = NSStackView()
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 8
        footer.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 14, right: 20)
        footer.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(line)
        content.addSubview(footer)
        footerStack = footer
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor), footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor), line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: footer.topAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor), scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor), stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor), stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])

        pill.font = NSFont.boldSystemFont(ofSize: 11)
        pill.drawsBackground = true
        pill.isBezeled = false
        add(row([label("Paperwork", size: 20, bold: true, wrap: false), pill], spacing: 12))
        add(label("Reads the job from its 02 Selects, shows the ten job-system fields, and fills the Turnover, Archive and Alert forms into one PDF.",
                  color: tm.secondaryText), gap: 4)
        tplPath.font = NSFont.userFixedPitchFont(ofSize: 11)
        tplPath.lineBreakMode = .byTruncatingMiddle
        tplPath.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        add(row([label("Templates folder", color: tm.secondaryText, wrap: false), tplPath,
                 button("Open Templates Folder", #selector(openTemplates(_:))), button("Change\u{2026}", #selector(changeTemplates(_:)))]), gap: 10)
        tplDetail.font = NSFont.systemFont(ofSize: 12)
        tplDetail.preferredMaxLayoutWidth = 680
        add(tplDetail, gap: 4)

        drop.title = "Drop a job folder (or its 02 Selects) here"
        drop.subtitle = "from PhotoLab or the Finder \u{2014} or click to choose"
        drop.onDrop = { [weak self] p in if let f = p.first { self?.load(f) } }
        drop.onClick = { [weak self] in self?.choose() }
        add(drop, gap: 14)
        drop.heightAnchor.constraint(equalToConstant: 70).isActive = true
        drop.widthAnchor.constraint(equalToConstant: 700).isActive = true
        notice.preferredMaxLayoutWidth = 680
        add(notice, gap: 10)

        sourceLabel.textColor = tm.secondaryText
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        add(row([label("Job details", size: 15, bold: true, wrap: false), sourceLabel], spacing: 14), gap: 14)
        let grid = NSGridView()
        grid.rowSpacing = 6
        grid.columnSpacing = 14
        for (key, title) in TQCPaperwork.fields + [("three_star_count", "3-star images")] {
            let name = label(title, color: tm.secondaryText, wrap: false)
            let val = label("\u{2014}", wrap: true)
            val.isSelectable = true
            val.preferredMaxLayoutWidth = 440
            val.textColor = tm.secondaryText
            let copy = NSButton(title: "Copy", target: self, action: #selector(copyField(_:)))
            copy.bezelStyle = .rounded
            copy.controlSize = .small
            copy.font = NSFont.systemFont(ofSize: 11)
            copy.identifier = itemID(key)
            copy.isEnabled = false
            valueLabels[key] = val
            copyButtons[key] = copy
            grid.addRow(with: [name, val, copy])
        }
        grid.column(at: 0).width = 150
        grid.column(at: 1).width = 440
        add(grid, gap: 8)

        genButton = button("Generate Paperwork", #selector(generate(_:)), primary: true)
        clearButton = button("Clear", #selector(clear(_:)))
        revealButton = button("Show in PhotoLab", #selector(reveal(_:)))
        openButton = button("Open PDF", #selector(openPDF(_:)))
        resultLabel.font = NSFont.systemFont(ofSize: 12)
        resultLabel.preferredMaxLayoutWidth = 300
        footerStack.addArrangedSubview(row([genButton, clearButton, resultLabel, revealButton, openButton]))
        dashButton = button("Add to Dashboard", #selector(addToDashboard(_:)))
        bookButton = button("Copy for Bookmark", #selector(copyForBookmark(_:)))
        let board = button("Tracking Board\u{2026}", #selector(trackingBoard(_:)))
        footerStack.addArrangedSubview(row([dashButton, bookButton, board]))
        add(label("Finds or opens the tracking board in Chrome (logging in to the suite if a login is saved), opens ADD NEW and fills in these ten fields. Check them there, then click Apply.",
                  size: 12, color: tm.secondaryText), gap: 6)
        for b in [genButton, clearButton, dashButton, bookButton] as [NSButton] { b.isEnabled = false }
        hideResult()
        setNotice("", "info")
    }

    // MARK: notice + templates

    private func setNotice(_ text: String, _ kind: String) {
        notice.stringValue = text
        notice.isHidden = text.isEmpty
        notice.textColor = kind == "error" ? NSColor.systemRed : kind == "warn" ? NSColor.systemOrange : kind == "ok" ? NSColor.systemGreen : tm.text
    }

    private func setPill(_ text: String, _ color: NSColor) {
        pill.stringValue = "  \(text)  "
        pill.backgroundColor = color.withAlphaComponent(0.18)
        pill.textColor = color
    }

    func refreshTemplates() {
        let folder = TQCPaperwork.templatesDir
        tplPath.stringValue = (folder as NSString).abbreviatingWithTildeInPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var label = "Templates ready", color = NSColor.systemGreen, detail = ""
            if !TQC.isDir(folder) {
                (label, color, detail) = ("Templates folder missing", NSColor.systemRed, "The folder doesn\u{2019}t exist. Use Change\u{2026}, or Open Templates Folder to make it, and add the three PDFs.")
            } else {
                let results = TQCPDFFill.checkTemplates(folder)
                let missing = results.filter { $0.1 == "missing" }.map { $0.0 }
                let problems = results.filter { $0.1 == "problem" }.map { "\($0.0) \($0.2)." }
                if !missing.isEmpty || !problems.isEmpty {
                    var parts: [String] = []
                    if !missing.isEmpty { parts.append("Add \(missing.joined(separator: ", ")) to this folder.") }
                    parts += problems
                    label = missing.isEmpty ? "Check templates" : "\(missing.count) template\(missing.count == 1 ? "" : "s") missing"
                    color = NSColor.systemOrange
                    detail = parts.joined(separator: " ")
                }
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.setPill(label, color)
                s.tplDetail.stringValue = detail
                s.tplDetail.isHidden = detail.isEmpty
                s.tplDetail.textColor = color
            }
        }
    }

    @objc private func openTemplates(_ sender: Any?) {
        let folder = TQCPaperwork.templatesDir
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if !TQC.isDir(folder) {
                let r = PluginKit.shared.callAndWait("host.files.makeFolders", ["paths": [folder]], timeout: 60)
                if r.result == nil { DispatchQueue.main.async { self?.setNotice("The templates folder could not be made: \(r.message ?? "")", "error") }; return }
            }
            PluginKit.shared.reveal(folder, open: true)      // alpha.60: in PhotoLab, not the Finder
            DispatchQueue.main.async { self?.refreshTemplates() }
        }
    }

    @objc private func changeTemplates(_ sender: Any?) {
        let cur = TQCPaperwork.templatesDir
        // alpha.60: PhotoLab's own chooser.
        let picked = PluginKit.shared.choose(["title": "Templates Folder", "prompt": "Choose", "start": TQC.isDir(cur) ? cur : NSHomeDirectory(),
                                              "message": "Choose the folder with Turnover.pdf, Archive.pdf and Alert.pdf"])
        do {
            guard let path = picked.first else { return }
            let text = TQCPaperwork.jpgSettingsText(templatesDir: path)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ok = PluginKit.shared.callAndWait("host.sharedText.write", ["path": TQCPaperwork.jpgSettingsPath, "text": text], timeout: 30).result != nil
                DispatchQueue.main.async {
                    if !ok { self?.setNotice("The templates folder could not be saved. Nothing was changed.", "error") }
                    App.log.info("TQC-9 templates folder changed")
                    self?.refreshTemplates()
                }
            }
        }
    }

    // MARK: the job

    private func choose() {
        if working { return }
        if let path = PluginKit.shared.choose(["title": "Job Folder", "prompt": "Choose", "message": "Choose the finished job folder"]).first { load(path) }
    }

    private func hideResult() {
        savedPath = nil
        resultLabel.stringValue = ""
        openButton.isHidden = true
        revealButton.isHidden = true
    }

    private func setRow(_ key: String, _ value: String, copy: String? = nil) {
        values[key] = value
        clip[key] = copy ?? value
        valueLabels[key]?.stringValue = value.isEmpty ? "\u{2014}" : value
        valueLabels[key]?.textColor = value.isEmpty ? tm.secondaryText : tm.text
        copyButtons[key]?.isEnabled = !value.isEmpty
    }

    private func setDash(_ on: Bool) {
        dashButton.isEnabled = on && !dashBusy
        bookButton.isEnabled = on
    }

    func load(_ pathIn: String) {
        if working { setNotice("Still reading the last job. Wait for it to finish, then drop again.", "warn"); return }
        let path = TQC.normPath(pathIn)
        working = true
        job = nil
        hideResult()
        for (k, _) in TQCPaperwork.fields + [("three_star_count", "")] { setRow(k, "") }
        genButton.isEnabled = false
        clearButton.isEnabled = false
        setDash(false)
        sourceLabel.stringValue = "Reading\u{2026}"
        setNotice("Scanning \(TQC.base(path))\u{2026}", "info")
        App.log.info("TQC-10 paperwork: a job was dropped")
        let conf = TQCSettings.load()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (j, err) = TQCPaperwork.analyze([path], conf: conf, readMeta: { file in
                let r = PluginKit.shared.callAndWait("host.exif.read", ["files": [file], "args": TQCPaperwork.readArgs], timeout: 60)
                return (r.result?["records"] as? [Any])?.first as? [String: Any]
            }, progress: { t in DispatchQueue.main.async { if self?.working == true { self?.setNotice(t, "info") } } })
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.working = false
                if let job = j { s.onJob(job) } else {
                    s.sourceLabel.stringValue = "Drop a job to fill these in"
                    s.setNotice(err ?? "The job could not be read.", "error")
                    s.clearButton.isEnabled = true
                    App.log.warn("W-TQC-11 paperwork: the job could not be read")
                }
            }
        }
    }

    private func onJob(_ j: [String: Any]) {
        job = j
        for (k, _) in TQCPaperwork.fields { setRow(k, TQC.str(j[k])) }
        setRow("three_star_count", TQC.str(j["three_star_text"]), copy: TQC.str(j["three_star_count"]))
        let n = (j["file_count"] as? NSNumber)?.intValue ?? (j["file_count"] as? Int ?? 0)
        sourceLabel.stringValue = "Read from \(TQC.str(j["source_file"]))   \u{00B7}   \(n) image file\(n == 1 ? "" : "s")"
        setNotice("Check the values, then generate the paperwork.", "ok")
        genButton.isEnabled = true
        clearButton.isEnabled = true
        setDash(true)
    }

    @objc private func generate(_ sender: Any?) {
        guard !working, let j = job else { return }
        refreshTemplates()
        working = true
        genButton.isEnabled = false
        hideResult()
        setNotice("Generating the paperwork\u{2026}", "info")
        let folder = TQCPaperwork.templatesDir, outDir = TQCPaperwork.outputDir
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var notes: [String] = []
            let (data, name, err) = TQCPDFFill.generate(j, folder: folder, notes: &notes)
            var path: String? = nil, failure = err
            if let d = data {
                let r = PluginKit.shared.callAndWait("host.files.writeNew", ["folder": outDir, "name": name, "data": d.base64EncodedString(), "replace": true], timeout: 120)
                path = r.result?["path"] as? String
                if path == nil { failure = "PhotoLab could not save the PDF: \(r.message ?? "unknown problem"). Nothing was changed." }
                if let note = r.result?["note"] as? String, !note.isEmpty { notes.append(note) }
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.working = false
                s.genButton.isEnabled = true
                if let p = path {
                    s.savedPath = p
                    s.resultLabel.stringValue = "Saved to \((TQC.dir(p) as NSString).abbreviatingWithTildeInPath):  \(TQC.base(p))"
                    s.openButton.isHidden = false
                    s.revealButton.isHidden = false
                    s.setNotice(notes.isEmpty ? "Paperwork generated." : "Saved, but check this: " + notes.joined(separator: " "), notes.isEmpty ? "ok" : "warn")
                    App.log.info("TQC-12 paperwork PDF saved")
                } else {
                    s.setNotice(failure ?? "The PDF could not be made.", "error")
                    App.log.warn("W-TQC-13 paperwork PDF not made")
                }
            }
        }
    }

    @objc private func openPDF(_ sender: Any?) {
        if let p = savedPath, Sys.exists(p) { _ = NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
    }

    @objc private func reveal(_ sender: Any?) {
        if let p = savedPath, Sys.exists(p) { PluginKit.shared.reveal(p) }      // alpha.60: in PhotoLab
    }

    @objc private func clear(_ sender: Any?) {
        if working { return }
        job = nil
        for (k, _) in TQCPaperwork.fields + [("three_star_count", "")] { setRow(k, "") }
        hideResult()
        setNotice("", "info")
        sourceLabel.stringValue = "Drop a job to fill these in"
        genButton.isEnabled = false
        clearButton.isEnabled = false
        setDash(false)
    }

    @objc private func copyField(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue, let v = clip[key], !v.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(v, forType: .string)
        sender.title = "Copied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { sender.title = "Copy" }
    }

    // MARK: dashboard

    private var dashValues: [String: String] {
        var v: [String: String] = [:]
        for (k, _) in TQCPaperwork.fields { v[k] = values[k] ?? "" }
        return v
    }

    @objc private func addToDashboard(_ sender: Any?) { fillDashboard(replace: false) }

    private func fillDashboard(replace: Bool) {
        if dashBusy || working || job == nil { return }
        dashBusy = true
        dashButton.isEnabled = false
        dashButton.title = "Filling\u{2026}"
        setNotice("Filling the dashboard\u{2019}s new-job dialog in Chrome\u{2026}", "info")
        let v = dashValues
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = TQCDashboard.fill(v, replace: replace)
            DispatchQueue.main.async { self?.dashboardDone(res) }
        }
    }

    private func dashboardDone(_ res: [String: Any]) {
        dashBusy = false
        dashButton.title = "Add to Dashboard"
        setDash(job != nil && !working)
        let status = TQC.str(res["status"]), msg = TQC.str(res["message"])
        switch status {
        case "ok": setNotice(msg, "ok")
        case "partial": setNotice(msg, "warn")
        case "notempty":
            setNotice("", "info")
            let busy = (res["fields"] as? [String] ?? []).joined(separator: ", ")
            if ask("Replace what\u{2019}s in the dashboard dialog?", "The new-job dialog in Chrome already has something different in: \(busy).\n\nReplace it with this job\u{2019}s values?", "Replace") {
                fillDashboard(replace: true)
            } else {
                setNotice("Left the dashboard dialog as it was.", "info")
            }
        case "jsoff":
            setNotice("Chrome needs one setting turned on first (see the message).", "warn")
            if !ask("Turn on a Chrome setting", msg, "OK", other: "Copy for Bookmark") { copyForBookmark(nil) }
        default:
            setNotice(msg, "error")
        }
    }

    @objc private func copyForBookmark(_ sender: Any?) {
        guard job != nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TQCDashboard.bookmarkPacket(dashValues), forType: .string)
        setNotice("Copied. In Chrome, open the tracking board, click the \u{201C}Fill from Turnover QC\u{201D} bookmark and paste (\u{2318}V) into its box, then click OK.", "ok")
    }

    /// Where Add to Dashboard finds the board, and the suite login (the Turnover QC app's: shared).
    @objc private func trackingBoard(_ sender: Any?) {
        let a = PluginAlert()
        a.messageText = "Tracking board (Add to Dashboard)"
        a.informativeText = "Where Add to Dashboard finds the tracking board, and the suite login it uses when Chrome lands on the suite\u{2019}s login page. Shared with the Turnover QC app on this Mac; the password is kept in this Mac\u{2019}s Keychain, never in a file or the log."
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 128))
        func field(_ y: CGFloat, _ title: String, _ f: NSTextField) {
            let l = NSTextField(labelWithString: title)
            l.frame = NSRect(x: 0, y: y + 3, width: 110, height: 17)
            f.frame = NSRect(x: 116, y: y, width: 300, height: 22)
            v.addSubview(l); v.addSubview(f)
        }
        let addr = NSTextField(string: TQCDashboard.boardAddress)
        addr.placeholderString = "https://\u{2026} (filled in by itself the first time it works)"
        let user = NSTextField(string: TQCDashboard.loginUser)
        let pass = NSSecureTextField(string: "")
        pass.placeholderString = TQCDashboard.hasSavedLogin ? "saved (type to replace)" : ""
        field(100, "Board address", addr)
        field(66, "Username", user)
        field(32, "Password", pass)
        let st = NSTextField(labelWithString: TQCDashboard.hasSavedLogin ? "Login saved for \(TQCDashboard.loginUser)." : "No login saved.")
        st.font = NSFont.systemFont(ofSize: 11)
        st.textColor = NSColor.secondaryLabelColor
        st.frame = NSRect(x: 116, y: 6, width: 300, height: 16)
        v.addSubview(st)
        a.accessoryView = v
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Remove Login")
        a.window.initialFirstResponder = addr
        let r = a.runModal()
        if r == .alertSecondButtonReturn { return }
        if r == .alertThirdButtonReturn {
            if ask("Remove the saved suite login?", "Turnover QC will no longer log in to the suite for you. The password is deleted from this Mac\u{2019}s Keychain.", "Remove") {
                TQCDashboard.removeLogin()
                setNotice("The suite login was removed.", "info")
            }
            return
        }
        var msgs: [String] = []
        let ad = TQC.strip(addr.stringValue)
        if ad.isEmpty || ad.hasPrefix("http://") || ad.hasPrefix("https://") { TQCDashboard.boardAddress = ad }
        else { msgs.append("The address must start with http:// or https:// \u{2014} not saved.") }
        if !pass.stringValue.isEmpty {
            let (ok, m) = TQCDashboard.saveLogin(user: user.stringValue, password: pass.stringValue)
            msgs.append(ok ? "Login saved." : m)
        }
        setNotice(msgs.isEmpty ? "Saved." : msgs.joined(separator: " "), msgs.contains { $0.contains("not saved") || $0.contains("Keychain didn") || $0.hasPrefix("Type both") } ? "warn" : "ok")
    }

    private func ask(_ title: String, _ text: String, _ ok: String, other: String = "Cancel") -> Bool {
        let a = PluginAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: ok)
        a.addButton(withTitle: other)
        return a.runModal() == .alertFirstButtonReturn
    }
}

private final class TQCPaperFlipped: NSView {
    override var isFlipped: Bool { return true }
}
