// TurnoverQCWindow.swift
// Turnover QC (P27, alpha.47): the Turnover QC and Archive Prep app's job check inside PhotoLab.
// Right-click a job folder (or pictures in one) > Turnover QC: the job is scanned in the background
// (TurnoverScanner, read-only) and its problems are listed by kind, as in the app. Confirmations
// (empty fields, missing sidecars, spelling...) are kept for the job while PhotoLab runs, also across
// Rescan. Fixing names, Supp Cats and spelling in the files, and Prepare for Archive, come next.
// Nothing here changes a file. Logs: TQC-n codes, ASCII, no file or folder names.

import AppKit

/// What every Turnover QC window shares: the word list and the metadata reader.
enum TQCEngine {
    private static var spellStore: TQCSpell?
    private static let lock = NSLock()

    /// Loaded once (background), with the macOS spell checker asked as the app does.
    static func spell() -> TQCSpell {
        lock.lock(); defer { lock.unlock() }
        if let s = spellStore { return s }
        let s = TQCSpell(wordList: Bundle.main.path(forResource: "tqc-words", ofType: "txt"))   // in the plugin's Resources
        s.systemCheck = { list in
            var out: [String: [String]] = [:]
            let work = {
                let sc = NSSpellChecker.shared
                for w in list {
                    let r = sc.checkSpelling(of: w, startingAt: 0)
                    if r.location != NSNotFound && r.length > 0 {
                        let g = sc.guesses(forWordRange: NSRange(location: 0, length: (w as NSString).length), in: w, language: nil, inSpellDocumentWithTag: 0) ?? []
                        out[w] = Array(g.prefix(6))
                    }
                }
            }
            if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
            return out
        }
        App.log.info("TQC-1 word list loaded: \(s.wordCount) words")
        spellStore = s
        return s
    }

    /// ExifTool, as the app read (-json -struct -G1 for XMP and IPTC), asked of PhotoLab (its ExifTool,
    /// host.exif.read - reading only): 40 files a request, up to 4 at once.
    static func readExif(_ files: [String], progress: @escaping (Int, Int) -> Void, stop: @escaping () -> Bool) -> [String: [String: Any]] {
        var jobs: [([String], String)] = []
        let png = files.filter { $0.lowercased().hasSuffix(".png") }, other = files.filter { !$0.lowercased().hasSuffix(".png") }
        for i in stride(from: 0, to: other.count, by: 40) { jobs.append((Array(other[i..<min(i + 40, other.count)]), "-fast2")) }
        for i in stride(from: 0, to: png.count, by: 40) { jobs.append((Array(png[i..<min(i + 40, png.count)]), "-fast")) }
        var result: [String: [String: Any]] = [:]
        let lock = NSLock()
        var done = 0
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        for (chunk, flag) in jobs {
            q.addOperation {
                if stop() { return }
                let r = PluginKit.shared.callAndWait("host.exif.read", ["files": chunk, "args": ["-struct", "-G1", "-a", "-XMP:all", "-IPTC:all", flag]],
                                                     timeout: 120 + Double(chunk.count) * 3)
                var got: [String: [String: Any]] = [:]
                for case let rec as [String: Any] in (r.result?["records"] as? [Any] ?? []) { got[TQC.normPath(TQC.str(rec["SourceFile"]))] = rec }
                lock.lock()
                for (k, v) in got { result[k] = v }
                done += chunk.count
                let d = done
                lock.unlock()
                progress(d, files.count)
            }
        }
        q.waitUntilAllOperationsAreFinished()
        return result
    }
}

final class TurnoverQCWindow: NSWindowController, NSWindowDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate,
    NSTableViewDataSource, NSTableViewDelegate {

    private static var open: [String: TurnoverQCWindow] = [:]

    /// The job folder(s) of these paths (dropped or chosen; found in the background).
    static func open(for paths: [String], from window: NSWindow?) {
        DispatchQueue.global(qos: .userInitiated).async {
            var roots: [String] = []
            for p in paths { if let r = TQCScanner.jobRoot(for: p), !roots.contains(r) { roots.append(r) } }
            DispatchQueue.main.async {
                if roots.isEmpty {
                    let a = ThemedAlert()
                    a.messageText = "Not a job folder"
                    a.informativeText = "Turnover QC checks a job folder: the one that contains \u{201C}\(TQCConfig.rawsFolder)\u{201D} and \u{201C}\(TQCConfig.selectsFolder)\u{201D}. Drop a job folder (or one of the pictures in it). Nothing was changed."
                    a.addButton(withTitle: "OK")
                    a.runModal()
                    return
                }
                App.log.info("TQC-2 open \(roots.count) job(s)")
                for r in roots.prefix(8) { show(r) }
            }
        }
    }

    static func show(_ root: String) {
        let key = root.lowercased()
        if let w = open[key] { w.showWindow(nil); w.window?.makeKeyAndOrderFront(nil); return }
        let c = TurnoverQCWindow(root: root)
        open[key] = c
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        c.rescan(nil)
    }

    private var root: String
    private var result: TQCScanResult?
    private var scanning = false
    private let stopFlag = AtomicInt()
    private var token = 0
    /// Kept across Rescan (as the app's memory): issue key -> resolution; orphan choices; words.
    private var memory: [String: String] = [:]
    private var orphanChoice: [String: String] = [:]
    private var ignoreWords = Set<String>()

    private let header = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let countsLine = NSTextField(labelWithString: "")
    private let pill = NSTextField(labelWithString: "")
    private let outline = NSOutlineView()
    private let detailStack = NSStackView()
    private let detailScroll = NSScrollView()
    private let progressBar = NSProgressIndicator()
    private let statusLine = NSTextField(labelWithString: "")
    private var rescanButton: NSButton!
    private var stopButton: NSButton!
    private var archiveButton: NSButton!

    /// Outline rows: a kind, or an issue.
    private final class KindRow { let kind: String; init(_ k: String) { kind = k } }
    private var kindRows: [KindRow] = []
    private var selectedKey: String?

    /// alpha.49: the fix editors of the item shown.
    private var nameField: NSTextField?
    private var nameLength: NSTextField?
    private var jobField: NSTextField?
    private var jobLength: NSTextField?
    private var combo: NSComboBox?
    private var fixItems: [[String: Any]] = []
    private var pickedRow = 0
    private var busy = false

    /// The detail's file list.
    private var fileLines: [String] = []
    private var filePaths: [String] = []
    private weak var fileTable: NSTableView?

    private init(root: String) {
        self.root = root
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Turnover QC \u{2013} \(Paths.lastComponent(root))"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 760, height: 460)
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func windowWillClose(_ notification: Notification) {
        stopFlag.value = 1
        TurnoverQCWindow.open.removeValue(forKey: root.lowercased())
    }

    // MARK: Layout

    private func build() {
        guard let content = window?.contentView else { return }
        let tm = ThemeManager.shared
        window?.appearance = tm.appearance
        header.font = NSFont.boldSystemFont(ofSize: 17)
        header.stringValue = Paths.lastComponent(root)
        header.lineBreakMode = .byTruncatingMiddle
        subtitle.font = NSFont.systemFont(ofSize: 11)
        subtitle.textColor = tm.secondaryText
        subtitle.stringValue = root
        subtitle.lineBreakMode = .byTruncatingMiddle
        countsLine.font = NSFont.systemFont(ofSize: 12)
        countsLine.textColor = tm.secondaryText
        pill.font = NSFont.boldSystemFont(ofSize: 12)
        pill.alignment = .right

        let col = NSTableColumn(identifier: itemID("issue"))
        col.title = "Issues"
        col.width = 320
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.rowHeight = 22
        outline.dataSource = self
        outline.delegate = self
        outline.indentationPerLevel = 14
        let leftScroll = NSScrollView()
        leftScroll.documentView = outline
        leftScroll.hasVerticalScroller = true
        leftScroll.borderType = .bezelBorder

        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 8
        detailStack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        let doc = TQCFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(detailStack)
        detailScroll.documentView = doc
        detailScroll.hasVerticalScroller = true
        detailScroll.borderType = .bezelBorder
        detailScroll.drawsBackground = false
        NSLayoutConstraint.activate([
            detailStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            detailStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            detailStack.topAnchor.constraint(equalTo: doc.topAnchor),
            detailStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor),
        ])

        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        statusLine.font = NSFont.systemFont(ofSize: 11)
        statusLine.textColor = tm.secondaryText
        statusLine.lineBreakMode = .byTruncatingTail
        rescanButton = NSButton(title: "Rescan", target: self, action: #selector(rescan(_:)))
        stopButton = NSButton(title: "Stop", target: self, action: #selector(stop(_:)))
        let showJob = NSButton(title: "Show Job in PhotoLab", target: self, action: #selector(showJob(_:)))
        let paperwork = NSButton(title: "Paperwork\u{2026}", target: self, action: #selector(openPaperwork(_:)))
        archiveButton = NSButton(title: "Prepare for Archive", target: self, action: #selector(prepareForArchive(_:)))
        archiveButton.isEnabled = false
        archiveButton.toolTip = "When everything is resolved: each raw's XMP sidecar is embedded into it and checked; then the sidecars and camera JPGs go to the Trash"

        for v in [header, subtitle, countsLine, pill, leftScroll, detailScroll, progressBar, statusLine, rescanButton, stopButton, showJob, paperwork, archiveButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -12),
            pill.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            pill.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            subtitle.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            subtitle.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            countsLine.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 4),
            countsLine.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            countsLine.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            leftScroll.topAnchor.constraint(equalTo: countsLine.bottomAnchor, constant: 12),
            leftScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            leftScroll.widthAnchor.constraint(equalToConstant: 340),
            leftScroll.bottomAnchor.constraint(equalTo: progressBar.topAnchor, constant: -10),
            detailScroll.topAnchor.constraint(equalTo: leftScroll.topAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: leftScroll.trailingAnchor, constant: 10),
            detailScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            detailScroll.bottomAnchor.constraint(equalTo: leftScroll.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            progressBar.widthAnchor.constraint(equalToConstant: 160),
            progressBar.centerYAnchor.constraint(equalTo: rescanButton.centerYAnchor),
            statusLine.leadingAnchor.constraint(equalTo: progressBar.trailingAnchor, constant: 10),
            statusLine.centerYAnchor.constraint(equalTo: rescanButton.centerYAnchor),
            statusLine.trailingAnchor.constraint(lessThanOrEqualTo: paperwork.leadingAnchor, constant: -10),
            paperwork.trailingAnchor.constraint(equalTo: showJob.leadingAnchor, constant: -8),
            paperwork.centerYAnchor.constraint(equalTo: archiveButton.centerYAnchor),
            archiveButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            archiveButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            rescanButton.trailingAnchor.constraint(equalTo: archiveButton.leadingAnchor, constant: -8),
            rescanButton.centerYAnchor.constraint(equalTo: archiveButton.centerYAnchor),
            stopButton.trailingAnchor.constraint(equalTo: rescanButton.leadingAnchor, constant: -8),
            stopButton.centerYAnchor.constraint(equalTo: archiveButton.centerYAnchor),
            showJob.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -8),
            showJob.centerYAnchor.constraint(equalTo: archiveButton.centerYAnchor),
        ])
        statusLine.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        waitingDetail()
    }

    // MARK: Scanning

    @objc func rescan(_ sender: Any?) {
        if scanning || busy { return }
        prepared = false
        scanning = true
        stopFlag.value = 0
        token += 1
        let myToken = token
        rescanButton.isEnabled = false
        stopButton.isEnabled = true
        progressBar.doubleValue = 0
        progressBar.isHidden = false
        statusLine.stringValue = "Scanning\u{2026}"
        pill.stringValue = ""
        let root = self.root, ignore = ignoreWords, flag = stopFlag
        let started = Date()
        App.log.info("TQC-3 scan started")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let settings = TQCSettings.load()
            let spell = TQCEngine.spell()
            let res = TQCScanner.scan(root, settings: settings, readExif: { files, prog, stop in
                TQCEngine.readExif(files, progress: prog, stop: stop)
            }, spell: spell, ignoreWords: ignore, progress: { msg, frac in
                DispatchQueue.main.async {
                    guard let s = self, s.token == myToken else { return }
                    s.statusLine.stringValue = msg
                    if frac >= 0 { s.progressBar.doubleValue = frac }
                }
            }, stop: { flag.value != 0 })
            let secs = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                guard let s = self, s.token == myToken else { return }
                s.scanning = false
                s.rescanButton.isEnabled = true
                s.stopButton.isEnabled = false
                s.progressBar.isHidden = true
                guard let r = res else {
                    App.log.info("TQC-4 scan stopped by user")
                    s.statusLine.stringValue = "Scan stopped. Nothing was changed."
                    return
                }
                App.log.info(String(format: "TQC-5 scan done in %.1f s: %d raws, %d selects, %d issues", secs, r.raws.count, r.selects.count, r.allIssues.count))
                if !TQCSettings.fileExists { App.log.warn("W-TQC-1 the Turnover QC app's settings file was not found: neutral default categories used") }
                s.apply(r)
            }
        }
    }

    @objc func stop(_ sender: Any?) { stopFlag.value = 1 }

    private func apply(_ r: TQCScanResult) {
        // The confirmations made before carry over (same key = same problem).
        for i in r.allIssues {
            if let m = memory[i.key] { i.resolve(m) }
        }
        result = r
        let c = r.counts
        var parts = ["\(c.raws) raw\(c.raws == 1 ? "" : "s")", "\(c.sidecars) sidecar\(c.sidecars == 1 ? "" : "s")",
                     "\(c.jpgs) camera JPG\(c.jpgs == 1 ? "" : "s")", "\(c.selects) select\(c.selects == 1 ? "" : "s")"]
        if !TQCSettings.fileExists { parts.append("Turnover QC app settings not found: example categories used") }
        countsLine.stringValue = parts.joined(separator: "  \u{00B7}  ")
        kindRows = TQCScanner.kinds.filter { !r.issues(ofKind: $0).isEmpty }.map { KindRow($0) }
        outline.reloadData()
        for k in kindRows { outline.expandItem(k) }
        refreshChrome()
        if let key = selectedKey, let i = r.issues[key], !i.resolved || r.openIssues.isEmpty == false { select(i) }
        else if let first = r.openIssues.first { select(first) }
        else if r.allIssues.isEmpty { summaryDetail(); summaryDone() } else { summaryDone() }
    }

    private func refreshChrome() {
        guard let r = result else { return }
        let open = r.openIssues
        archiveButton.isEnabled = open.isEmpty && !busy && !scanning && !prepared
        let must = open.filter { $0.blocking }.count
        if open.isEmpty {
            pill.stringValue = "\u{25CF} Ready for archive"
            pill.textColor = NSColor.systemGreen
            statusLine.stringValue = "Everything is resolved."
        } else if must > 0 {
            pill.stringValue = "\u{25CF} \(must) must be fixed"
            pill.textColor = NSColor.systemRed
            statusLine.stringValue = "\(must) item(s) must be fixed, \(open.count - must) need confirming."
        } else {
            pill.stringValue = "\u{25CF} \(open.count) to confirm"
            pill.textColor = NSColor.systemOrange
            statusLine.stringValue = "\(open.count) item(s) need confirming."
        }
        outline.reloadData()
    }

    // MARK: Outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let r = result else { return 0 }
        if item == nil { return kindRows.count }
        if let k = item as? KindRow { return r.issues(ofKind: k.kind).count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return kindRows[index] }
        if let k = item as? KindRow, let r = result { return r.issues(ofKind: k.kind)[index] }
        return NSNull()
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { return item is KindRow }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let tm = ThemeManager.shared
        let cell = NSTableCellView()
        let t = NSTextField(labelWithString: "")
        t.lineBreakMode = .byTruncatingTail
        t.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(t)
        cell.textField = t
        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            t.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            t.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        if let k = item as? KindRow, let r = result {
            let all = r.issues(ofKind: k.kind), open = all.filter { !$0.resolved }.count
            t.font = NSFont.boldSystemFont(ofSize: 12)
            t.stringValue = "\(TQCScanner.kindNav(k.kind))  (\(open == 0 ? "done" : "\(open) open"))"
            t.textColor = open == 0 ? tm.secondaryText : tm.text
        } else if let i = item as? TQCIssue {
            let a = NSMutableAttributedString()
            let dot: (String, NSColor) = i.resolved ? ("\u{2713} ", NSColor.systemGreen) : (i.blocking ? ("\u{25CF} ", NSColor.systemRed) : ("\u{25CF} ", NSColor.systemOrange))
            a.append(NSAttributedString(string: dot.0, attributes: [.foregroundColor: dot.1, .font: NSFont.systemFont(ofSize: 12)]))
            a.append(NSAttributedString(string: i.title, attributes: [.foregroundColor: i.resolved ? tm.secondaryText : tm.text, .font: NSFont.systemFont(ofSize: 12)]))
            t.attributedStringValue = a
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let item = outline.item(atRow: outline.selectedRow)
        if let i = item as? TQCIssue { selectedKey = i.key; showIssue(i) }
        else if let k = item as? KindRow { selectedKey = nil; showCategory(k.kind) }
    }

    private func select(_ i: TQCIssue) {
        for k in kindRows where k.kind == i.kind { outline.expandItem(k) }
        let row = outline.row(forItem: i)
        if row >= 0 {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
        selectedKey = i.key
        showIssue(i)
    }

    // MARK: Detail

    private func clearDetail() {
        for v in detailStack.arrangedSubviews { detailStack.removeArrangedSubview(v); v.removeFromSuperview() }
        fileTable = nil
    }

    private func label(_ text: String, size: CGFloat = 13, bold: Bool = false, color: NSColor? = nil) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: text)
        t.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        t.textColor = color ?? ThemeManager.shared.text
        t.isSelectable = true
        t.preferredMaxLayoutWidth = 560
        return t
    }

    private func eyebrow(_ text: String) -> NSTextField {
        return label(text.uppercased(), size: 10, bold: true, color: ThemeManager.shared.secondaryText)
    }

    private func button(_ title: String, primary: Bool = false, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        if primary { b.keyEquivalent = "\r" }
        return b
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 8
        return s
    }

    private func add(_ v: NSView, gap: CGFloat = 8) {
        if let last = detailStack.arrangedSubviews.last { detailStack.setCustomSpacing(gap, after: last) }
        detailStack.addArrangedSubview(v)
    }

    private func waitingDetail() {
        clearDetail()
        add(label("Checking this job\u{2026}", size: 15, bold: true))
        add(label("The results appear here as soon as the scan finishes. Nothing in the job is changed by the check.", color: ThemeManager.shared.secondaryText))
    }

    private func summaryDetail() {
        clearDetail()
        add(label("Nothing to fix", size: 17, bold: true))
        add(label("The check found nothing that needs attention in this job.", color: ThemeManager.shared.secondaryText))
    }

    private func statusText(_ i: TQCIssue) -> NSTextField {
        if i.resolved { return label("\u{25CF}  Resolved \u{2014} " + i.resolution, color: NSColor.systemGreen) }
        if i.blocking { return label("\u{25CF}  Must be fixed before archiving", color: NSColor.systemRed) }
        return label("\u{25CF}  Needs your confirmation", color: NSColor.systemOrange)
    }

    private func filesBox(lines: [String], paths: [String]) {
        fileLines = lines
        filePaths = paths
        let t = NSTableView(frame: NSRect(x: 0, y: 0, width: 580, height: 100))
        // alpha.48: known as the file list BEFORE it gets its data source (setting it asks for the row
        // count at once; asked too early, it answered 0 and the list stayed empty).
        fileTable = t
        let c = NSTableColumn(identifier: itemID("file"))
        c.width = 560
        t.addTableColumn(c)
        t.headerView = nil
        t.rowHeight = 18
        t.dataSource = self
        t.delegate = self
        t.target = self
        t.doubleAction = #selector(showFile(_:))
        t.usesAlternatingRowBackgroundColors = true
        let s = NSScrollView()
        s.documentView = t
        s.hasVerticalScroller = true
        s.borderType = .bezelBorder
        s.translatesAutoresizingMaskIntoConstraints = false
        let rows = min(10, max(3, lines.count))
        s.heightAnchor.constraint(equalToConstant: CGFloat(rows) * 18 + 6).isActive = true
        s.widthAnchor.constraint(equalToConstant: 580).isActive = true
        add(s, gap: 4)
        t.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return tableView === fileTable ? fileLines.count : 0 }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let t = notification.object as? NSTableView, t === fileTable, t.selectedRow >= 0, t.selectedRow < fixItems.count else { return }
        pickedRow = t.selectedRow
        let it = fixItems[pickedRow]
        if let f = nameField {
            f.stringValue = (it["proposed"] as? String) ?? TQC.base(it["path"] as? String ?? "")
            updateLengths()
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = NSTextField(labelWithString: row < fileLines.count ? fileLines[row] : "")
        t.font = NSFont.systemFont(ofSize: 11)
        t.lineBreakMode = .byTruncatingMiddle
        t.toolTip = row < filePaths.count ? filePaths[row] : nil
        return t
    }

    private func showIssue(_ i: TQCIssue) {
        clearDetail()
        nameField = nil; nameLength = nil; jobField = nil; jobLength = nil; combo = nil; fixItems = []; pickedRow = 0
        let tm = ThemeManager.shared
        add(eyebrow(TQCScanner.kindTitle(i.kind)))
        add(label(i.title, size: 17, bold: true), gap: 4)
        add(label(i.message), gap: 8)
        add(statusText(i), gap: 12)
        let parent = TQC.dir(root)
        if i.kind == "typo" && i.data["suggestions"] == nil {
            i.data["suggestions"] = TQCEngine.spell().suggestions(i.data["word"] as? String ?? "")
        }
        let open = !i.resolved
        if i.kind == "name", let items = i.data["items"] as? [[String: Any]] {
            fixItems = items
            if open {
                add(row([button("Rename all \(items.count) with suggested names", primary: true, #selector(renameAllNames(_:)))]), gap: 14)
            }
            add(eyebrow("Current name  \u{2192}  suggested name  \u{00B7}  click to pick, double-click to show it in PhotoLab"), gap: 18)
            filesBox(lines: items.map { "\(TQC.base($0["path"] as? String ?? ""))  \u{2192}  \($0["proposed"] as? String ?? "")" },
                     paths: items.map { $0["path"] as? String ?? "" })
            if open {
                add(label("Or pick one above and give it your own name:", bold: true), gap: 16)
                let f = textField(items.first?["proposed"] as? String ?? "")
                nameField = f
                add(f, gap: 6)
                add(row([button("Rename selected", #selector(renameSelectedItem(_:)))]), gap: 10)
            }
        } else if i.kind == "pathlen", let items = i.data["items"] as? [[String: Any]] {
            fixItems = items
            if open, let first = items.first {
                add(label("Fix them all: shorten the job folder name", bold: true), gap: 14)
                add(label("The job folder name is part of every path. Removing \(first["over"] ?? 0) character(s) from it fixes all \(items.count).", color: tm.secondaryText), gap: 2)
                let jf = textField(TQC.base(root))
                jobField = jf
                let jl = label("", size: 11, color: tm.secondaryText)
                jobLength = jl
                add(jf, gap: 6)
                add(jl, gap: 2)
                add(row([button("Rename job folder", primary: true, #selector(renameJobFolder(_:)))]), gap: 8)
            }
            add(eyebrow("Paths over the limit (longest first)  \u{00B7}  click to pick, double-click to show it in PhotoLab"), gap: 20)
            filesBox(lines: items.map { "\($0["length"] ?? 0) (+\($0["over"] ?? 0))   \(TQC.relPath($0["path"] as? String ?? "", parent))" },
                     paths: items.map { $0["path"] as? String ?? "" })
            if open, let first = items.first {
                add(label("Or shorten the one selected above:", bold: true), gap: 16)
                let f = textField(TQC.base(first["path"] as? String ?? ""))
                nameField = f
                let l = label("", size: 11, color: tm.secondaryText)
                nameLength = l
                add(f, gap: 6)
                add(l, gap: 2)
                add(row([button("Rename selected", #selector(renameSelectedItem(_:)))]), gap: 8)
            }
            updateLengths()
        } else if !i.files.isEmpty {
            add(eyebrow("Affected files (\(i.files.count))  \u{00B7}  double-click to show it in PhotoLab"), gap: 18)
            filesBox(lines: i.files, paths: i.files.map { TQC.join(parent, $0) })
        }
        var buttons: [NSButton] = []
        let confirmable = ["empty", "sidecar", "orphan", "read", "structure", "typo", "sync"]
        if i.resolved {
            if confirmable.contains(i.kind) && !i.resolution.hasPrefix("Replaced") { buttons.append(button("Undo", #selector(undoIssue(_:)))) }
        } else {
            switch i.kind {
            case "empty":
                buttons.append(button("Confirm: intentionally empty", primary: true, #selector(confirmEmpty(_:))))
                add(label("Or fill in the field in Photo Mechanic, save, and Rescan.", color: tm.secondaryText), gap: 12)
            case "typo":
                let sugg = i.data["suggestions"] as? [String] ?? []
                add(label("Replace \u{201C}\(i.title)\u{201D} with:", bold: true), gap: 16)
                let c = comboBox(sugg.first ?? i.title, items: sugg)
                combo = c
                add(c, gap: 6)
                buttons.append(button("Replace in files", primary: true, #selector(replaceTypo(_:))))
                buttons.append(button("Spelled correctly", #selector(spelledCorrectly(_:))))
                buttons.append(button("Add to dictionary", #selector(addToDictionary(_:))))
                add(row(buttons), gap: 16)
                buttons = []
                add(label("\u{201C}Replace in files\u{201D} rewrites the text fields that contain the word, where PhotoLab writes metadata (Settings > Contact Sheet: the sidecar and/or inside the raw; DNGs inside). \u{201C}Add to dictionary\u{201D} remembers the word for future jobs, in the Turnover QC app too.", color: tm.secondaryText), gap: 12)
            case "suppcat":
                let pos = i.data["position"] as? Int ?? 1
                let sugg = i.data["suggestions"] as? [String] ?? []
                add(label("Supp Cat \(pos) should be:", bold: true), gap: 16)
                let c = comboBox(sugg.first ?? "", items: sugg)
                combo = c
                add(c, gap: 6)
                if (i.data["mode"] as? String) == "gap" {
                    buttons.append(button("Set Supp Cat \(pos) in files", primary: true, #selector(replaceSuppCat(_:))))
                } else {
                    buttons.append(button("Replace Supp Cat \(pos) in files", primary: true, #selector(replaceSuppCat(_:))))
                    add(row(buttons), gap: 16)
                    buttons = [button("Insert as Supp Cat \(pos) (moves \u{201C}\(i.data["value"] as? String ?? "")\u{201D} down to Supp Cat \(pos + 1))", #selector(insertSuppCat(_:)))]
                }
                add(row(buttons), gap: buttons.count == 1 && (i.data["mode"] as? String) != "gap" ? 8 : 16)
                buttons = []
                add(label("This rewrites the Supp Cats in the affected files (where PhotoLab writes metadata), then rescans. You can also fix it in Photo Mechanic and Rescan. A new category that should be accepted is added in the Turnover QC app's Settings (PhotoLab reads the same settings).", color: tm.secondaryText), gap: 12)
            case "orphan":
                let n = i.files.count, what = n == 1 ? "it" : "all \(n)"
                buttons.append(button("Keep " + what, primary: true, #selector(orphanKeep(_:))))
                buttons.append(button("Delete \(what) during archive prep", #selector(orphanDelete(_:))))
            case "sidecar":
                let n = i.files.count
                buttons.append(button(n == 1 ? "Confirm: archive this raw as it is" : "Confirm: archive all \(n) raws as they are", primary: true, #selector(confirmNoSidecar(_:))))
            case "sync":
                buttons.append(button("Make them match (the newest wins)", primary: true, #selector(syncPairs(_:))))
                buttons.append(button("Confirm: leave them as they are", #selector(confirmExpected(_:))))
            case "read", "structure":
                buttons.append(button("Confirm: this is expected", primary: true, #selector(confirmExpected(_:))))
            case "fill":
                buttons.append(button("Rescan", #selector(rescan(_:))))
                add(label("Placeholders can\u{2019}t be confirmed away \u{2014} replace the text in Photo Mechanic, then Rescan.", color: tm.secondaryText), gap: 12)
            default:
                break
            }
        }
        if !buttons.isEmpty { add(row(buttons), gap: 16) }
    }

    private func textField(_ value: String) -> NSTextField {
        let f = NSTextField(string: value)
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: 520).isActive = true
        f.target = self
        f.action = #selector(lengthsChanged(_:))
        NotificationCenter.default.addObserver(self, selector: #selector(lengthsChanged(_:)), name: NSControl.textDidChangeNotification, object: f)
        return f
    }

    private func comboBox(_ value: String, items: [String]) -> NSComboBox {
        let c = NSComboBox()
        c.addItems(withObjectValues: items)
        c.stringValue = value
        c.completes = true
        c.numberOfVisibleItems = 12
        c.translatesAutoresizingMaskIntoConstraints = false
        c.widthAnchor.constraint(equalToConstant: 420).isActive = true
        return c
    }

    @objc private func lengthsChanged(_ sender: Any?) { updateLengths() }

    /// The resulting path lengths as you type (as the app shows).
    private func updateLengths() {
        let limit = TQCConfig.maxPathLength
        if let jf = jobField, let jl = jobLength, let first = fixItems.first {
            let total = first["length"] as? Int ?? 0
            let n = total - TQC.base(root).utf16.count + jf.stringValue.utf16.count
            jl.stringValue = "Longest path after renaming: \(n) characters (limit \(limit))" + (n > limit ? " \u{2014} still \(n - limit) over" : "")
            jl.textColor = n > limit ? NSColor.systemRed : NSColor.systemGreen
        }
        if let f = nameField, let l = nameLength, pickedRow < fixItems.count {
            let it = fixItems[pickedRow]
            let total = it["length"] as? Int ?? 0
            let n = total - TQC.base(it["path"] as? String ?? "").utf16.count + f.stringValue.utf16.count
            l.stringValue = "This path after renaming: \(n) characters (limit \(limit))" + (n > limit ? " \u{2014} still \(n - limit) over" : "")
            l.textColor = n > limit ? NSColor.systemRed : NSColor.systemGreen
        }
    }

    private func showCategory(_ kind: String) {
        guard let r = result else { return }
        clearDetail()
        let issues = r.issues(ofKind: kind), open = issues.filter { !$0.resolved }
        add(eyebrow("Category"))
        add(label(TQCScanner.kindTitle(kind), size: 17, bold: true), gap: 4)
        add(label("\(issues.count) item(s), \(open.count) still open."), gap: 6)
        var buttons: [NSButton] = []
        if !open.isEmpty {
            switch kind {
            case "empty":
                buttons.append(button("Confirm all \(open.count) as intentionally empty", primary: true, #selector(confirmAllEmpty(_:))))
                add(eyebrow("Empty fields"), gap: 20)
                add(label(open.map { "\u{2022}  \($0.title)  (\($0.files.count) file\($0.files.count == 1 ? "" : "s"))" }.joined(separator: "\n")), gap: 6)
            case "typo":
                buttons.append(button("All spelled correctly", #selector(allSpelledCorrectly(_:))))
                add(eyebrow("Words"), gap: 20)
                add(label(open.map { $0.title }.joined(separator: ", ")), gap: 6)
            case "read", "structure":
                buttons.append(button("Confirm all", #selector(confirmAllOfKind(_:))))
            case "fill":
                buttons.append(button("Rescan", #selector(rescan(_:))))
            default:
                add(label("Pick an item in the list.", color: ThemeManager.shared.secondaryText), gap: 6)
            }
        }
        if !buttons.isEmpty { add(row(buttons), gap: 16) }
        currentKind = kind
    }
    private var currentKind: String?

    // MARK: Confirmations (in memory, for this job)

    private var current: TQCIssue? {
        guard let k = selectedKey else { return nil }
        return result?.issues[k]
    }

    private func resolve(_ list: [TQCIssue], _ text: String) {
        for i in list { i.resolve(text); memory[i.key] = text }
        App.log.info("TQC-6 \(list.count) item(s) confirmed")
        advance()
    }

    /// After a confirmation: the next open item (as the app).
    private func advance() {
        refreshChrome()
        guard let r = result else { return }
        let all = r.allIssues
        let from = selectedKey.flatMap { k in all.firstIndex { $0.key == k } } ?? -1
        if let next = all.dropFirst(from + 1).first(where: { !$0.resolved }) ?? r.openIssues.first { select(next) }
        else { summaryDone() }
    }

    private func summaryDone() {
        clearDetail()
        add(label("Everything is resolved", size: 17, bold: true))
        add(label("Click Prepare for Archive: each raw's XMP sidecar is embedded into the raw and read back to check it; only after a raw passes are its sidecar and camera JPG moved to the Trash.", color: ThemeManager.shared.secondaryText))
        add(row([button("Prepare for Archive", primary: true, #selector(prepareForArchive(_:)))]), gap: 16)
    }

    // MARK: Prepare for Archive (alpha.50)

    private var prepared = false

    @objc func prepareForArchive(_ sender: Any?) {
        guard let r = result, r.openIssues.isEmpty, !busy, !scanning else { NSSound.beep(); return }
        let orphanDelete = orphanChoice.filter { $0.value == "delete" }.map { $0.key }.sorted()
        busy = true
        archiveButton.isEnabled = false
        statusLine.stringValue = "Looking at the job\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let exists: (String) -> Bool = { Sys.exists($0) }
            let plan = TQCArchivePlan.embedList(r, exists: exists)
            let all = Set(plan.pairs.map { $0.image })
            let est = TQCArchivePlan.removals(r, verified: all, noSidecar: Set(plan.noSidecar), deleteOrphans: orphanDelete, exists: exists)
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.busy = false
                var lines = ["\(plan.pairs.count) raw(s): the XMP sidecar is embedded into the raw and read back to check it."]
                if !plan.noSidecar.isEmpty { lines.append("\(plan.noSidecar.count) raw(s) without a sidecar stay as they are.") }
                lines.append("Then, only for raws that passed: \(est.sidecars.count) sidecar(s) and \(est.jpgs.count) camera JPG(s) go to the Trash" + (est.orphans.isEmpty ? "." : ", and the \(est.orphans.count) unmatched JPG(s) you chose to delete."))
                lines.append("A raw that fails the check keeps its sidecar and JPG. Stop works between raws; nothing is removed after a stop.")
                guard s.ask("Prepare \u{201C}\(Paths.lastComponent(s.root))\u{201D} for archive?\n\n" + lines.joined(separator: "\n\n"), "Prepare for Archive") else {
                    s.refreshChrome(); return
                }
                s.runPrepare(r, plan: plan, orphanDelete: orphanDelete)
            }
        }
    }

    private func runPrepare(_ r: TQCScanResult, plan: (pairs: [(image: String, sidecar: String)], noSidecar: [String]), orphanDelete: [String]) {
        busy = true
        stopFlag.value = 0
        rescanButton.isEnabled = false
        stopButton.isEnabled = true
        archiveButton.isEnabled = false
        progressBar.isHidden = false
        progressBar.isIndeterminate = false
        progressBar.doubleValue = 0
        let flag = stopFlag
        let started = Date()
        App.log.info("TQC-10 prepare for archive: \(plan.pairs.count) raw(s) to embed, \(plan.noSidecar.count) without a sidecar")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // PhotoLab embeds (its checked swap: new version beside, read back, then in place).
            let kit = PluginKit.shared
            var callID = 0
            let sem = DispatchSemaphore(value: 0)
            var reply: PluginReply = .failure(code: PluginProtocol.Code.gone, message: "PhotoLab did not answer")
            callID = kit.call("host.files.embedSidecars", ["pairs": plan.pairs.map { ["image": $0.image, "sidecar": $0.sidecar] }], progress: { p in
                let n = (p["done"] as? NSNumber)?.intValue ?? 0, t = (p["total"] as? NSNumber)?.intValue ?? 0
                DispatchQueue.main.async {
                    self?.statusLine.stringValue = "Embedding metadata \(min(n + 1, t)) of \(t)\u{2026}"
                    self?.progressBar.doubleValue = t > 0 ? 0.9 * Double(n) / Double(t) : 0.9
                }
            }) { r in reply = r; sem.signal() }
            // Stop asks PhotoLab to stop between raws.
            while sem.wait(timeout: .now() + 0.25) == .timedOut {
                if flag.value == 1 { kit.cancel(callID); flag.value = 2 }
            }
            var emb = TQCEmbedResult()
            if let res = reply.result {
                emb.embedded = res["embedded"] as? [String] ?? []
                emb.failed = (res["failed"] as? [[String: Any]] ?? []).map { (path: $0["path"] as? String ?? "", why: $0["why"] as? String ?? "") }
                emb.notes = res["notes"] as? [String] ?? []
                emb.cancelled = (res["cancelled"] as? Bool) ?? false
            } else {
                emb.cancelled = true
                emb.notes = ["PhotoLab could not embed: " + (reply.message ?? "no answer") + ". Nothing was removed."]
            }
            var removed = (sidecars: [String](), jpgs: [String](), orphans: [String]())
            var kept: [String] = []
            var removeFailed: [(String, String)] = []
            var deletedPermanently = 0
            if !emb.cancelled {
                let exists: (String) -> Bool = { Sys.exists($0) }
                let rem = TQCArchivePlan.removals(r, verified: Set(emb.embedded), noSidecar: Set(plan.noSidecar), deleteOrphans: orphanDelete, exists: exists)
                kept = rem.keptSidecars
                DispatchQueue.main.async { self?.statusLine.stringValue = "Moving sidecars and camera JPGs to the Trash\u{2026}" }
                let list = rem.sidecars + rem.jpgs + rem.orphans
                var noTrash: [String] = []
                if !list.isEmpty {
                    let tr = kit.callAndWait("host.files.trash", ["paths": list])
                    if let res = tr.result {
                        for f in res["failed"] as? [[String: Any]] ?? [] {
                            let path = f["path"] as? String ?? ""
                            if (f["noTrash"] as? Bool) == true { noTrash.append(path) } else { removeFailed.append((path, f["why"] as? String ?? "")) }
                        }
                    } else {
                        for p in list { removeFailed.append((p, tr.message ?? "PhotoLab did not answer")) }
                    }
                }
                if !noTrash.isEmpty {
                    // PhotoLab S1: a volume without a Trash - PhotoLab itself asks before deleting permanently.
                    let d = kit.callAndWait("host.files.deletePermanently", ["paths": noTrash,
                        "reason": "They are the sidecars and camera JPGs of raws whose metadata was embedded into the raw and checked."], timeout: 3600)
                    if let res = d.result, (res["declined"] as? Bool) != true {
                        deletedPermanently = (res["done"] as? [String] ?? []).count
                        for f in res["failed"] as? [[String: Any]] ?? [] { removeFailed.append((f["path"] as? String ?? "", f["why"] as? String ?? "")) }
                    } else {
                        for p in noTrash { removeFailed.append((p, "kept (no Trash on that volume)")) }
                    }
                }
                let failedSet = Set(removeFailed.map { $0.0 })
                removed.sidecars = rem.sidecars.filter { !failedSet.contains($0) && !Sys.exists($0) }
                removed.jpgs = rem.jpgs.filter { !failedSet.contains($0) && !Sys.exists($0) }
                removed.orphans = rem.orphans.filter { !failedSet.contains($0) && !Sys.exists($0) }
            }
            let secs = Date().timeIntervalSince(started)
            App.log.info(String(format: "TQC-11 prepare %@ in %.0f s: %d embedded, %d failed, %d sidecars, %d camera JPGs, %d unmatched JPGs removed (%d permanently), %d could not be removed",
                                emb.cancelled ? "stopped" : "done", secs, emb.embedded.count, emb.failed.count, removed.sidecars.count,
                                removed.jpgs.count, removed.orphans.count, deletedPermanently, removeFailed.count))
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.busy = false
                s.rescanButton.isEnabled = true
                s.stopButton.isEnabled = false
                s.progressBar.isHidden = true
                let folders = Array(Set((removed.sidecars + removed.jpgs + removed.orphans + emb.embedded).map { TQC.dir($0) }))
                PluginKit.shared.foldersChanged(folders)
                s.showReadyForArchive(emb: emb, noSidecar: plan.noSidecar.count, removed: removed, kept: kept, removeFailed: removeFailed,
                                      permanently: deletedPermanently)
            }
        }
    }

    private func showReadyForArchive(emb: TQCEmbedResult, noSidecar: Int, removed: (sidecars: [String], jpgs: [String], orphans: [String]),
                                     kept: [String], removeFailed: [(String, String)], permanently: Int) {
        let tm = ThemeManager.shared
        let ok = !emb.cancelled && emb.failed.isEmpty && removeFailed.isEmpty
        prepared = !emb.cancelled
        clearDetail()
        add(eyebrow("Prepare for Archive"))
        add(label(emb.cancelled ? "Stopped" : (ok ? "Ready for Archive" : "Prepared, with problems"), size: 17, bold: true), gap: 4)
        var lines: [String] = []
        lines.append("\u{2022}  \(emb.embedded.count) raw(s): sidecar metadata embedded and checked")
        if noSidecar > 0 { lines.append("\u{2022}  \(noSidecar) raw(s) without a sidecar: left as they are") }
        if !emb.cancelled {
            let how = permanently > 0 ? " (\(permanently) deleted permanently: no Trash on that volume)" : ""
            lines.append("\u{2022}  \(removed.sidecars.count) sidecar(s), \(removed.jpgs.count) camera JPG(s)" + (removed.orphans.isEmpty ? "" : ", \(removed.orphans.count) unmatched JPG(s)") + " moved to the Trash" + how)
        }
        if !kept.isEmpty { lines.append("\u{2022}  \(kept.count) sidecar(s) kept: a raw using it did not pass") }
        add(label(lines.joined(separator: "\n")), gap: 10)
        if emb.cancelled {
            add(label("Stopped between raws: the raws done so far have their metadata embedded and keep their sidecars (nothing was removed). Running Prepare for Archive again is safe.", color: tm.secondaryText), gap: 10)
        }
        if !emb.failed.isEmpty {
            add(eyebrow("Raws that did not pass (\(emb.failed.count)) \u{2014} they keep their sidecar and JPG"), gap: 16)
            filesBox(lines: emb.failed.map { "\(TQC.base($0.path)): \($0.why)" }, paths: emb.failed.map { $0.path })
        }
        if !removeFailed.isEmpty {
            add(eyebrow("Not removed (\(removeFailed.count))"), gap: 16)
            filesBox(lines: removeFailed.map { "\(TQC.base($0.0)): \($0.1)" }, paths: removeFailed.map { $0.0 })
        }
        if !emb.notes.isEmpty { add(label(emb.notes.prefix(5).joined(separator: "\n") + (emb.notes.count > 5 ? "\n\u{2026}" : ""), color: tm.secondaryText), gap: 10) }
        pill.stringValue = emb.cancelled ? "\u{25CF} Stopped" : (ok ? "\u{25CF} Ready for archive" : "\u{25CF} Prepared, with problems")
        pill.textColor = emb.cancelled ? NSColor.systemOrange : (ok ? NSColor.systemGreen : NSColor.systemOrange)
        statusLine.stringValue = emb.cancelled ? "Stopped. Nothing was removed." : "Prepared. Rescan checks the job again."
        archiveButton.isEnabled = emb.cancelled
    }

    @objc private func confirmEmpty(_ sender: Any?) { if let i = current { resolve([i], "Confirmed intentionally empty") } }
    @objc private func confirmExpected(_ sender: Any?) { if let i = current { resolve([i], "Confirmed") } }
    @objc private func confirmNoSidecar(_ sender: Any?) { if let i = current { resolve([i], "Archive without a sidecar") } }

    // MARK: Fixes in the files (alpha.49) - through PhotoLab's checked file layer, never on the main thread

    private func ask(_ message: String, _ ok: String) -> Bool {
        let a = ThemedAlert()
        a.messageText = "Turnover QC"
        a.informativeText = message
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    private func inform(_ title: String, _ text: String) {
        let a = ThemedAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    /// Runs `work` in the background (it returns a problem text, or nil), then rescans.
    private func runFix(_ title: String, _ work: @escaping () -> String?) {
        if busy || scanning { NSSound.beep(); return }
        busy = true
        rescanButton.isEnabled = false
        progressBar.isHidden = false
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        statusLine.stringValue = title + "\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let problem = work()
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.busy = false
                s.progressBar.stopAnimation(nil)
                s.progressBar.isIndeterminate = false
                s.rescanButton.isEnabled = true
                if let p = problem { s.inform(title, p) }
                s.rescan(nil)
            }
        }
    }

    /// The job folder itself was renamed: the window follows it.
    private func jobMoved(to newRoot: String) {
        let old = root
        TurnoverQCWindow.open.removeValue(forKey: old.lowercased())
        root = newRoot
        TurnoverQCWindow.open[newRoot.lowercased()] = self
        var oc: [String: String] = [:]
        for (p, c) in orphanChoice { oc[p.hasPrefix(old + "/") ? newRoot + String(p.dropFirst(old.count)) : p] = c }
        orphanChoice = oc
        window?.title = "Turnover QC \u{2013} \(Paths.lastComponent(newRoot))"
        header.stringValue = Paths.lastComponent(newRoot)
        subtitle.stringValue = newRoot
    }

    /// Renames (deepest first, so a folder is renamed after what is inside it). Returns problems.
    private func renameAll(_ items: [(path: String, name: String)], root: String) -> (errors: [String], newRoot: String?) {
        let sorted = items.enumerated().sorted { a, b in
            let da = a.element.path.components(separatedBy: "/").count, db = b.element.path.components(separatedBy: "/").count
            return da != db ? da > db : a.offset < b.offset
        }.map { $0.element }
        var errors: [String] = []
        var newRoot: String?
        var done = 0
        for it in sorted {
            let r = PluginKit.shared.callAndWait("host.files.rename", ["path": it.path, "name": it.name], timeout: 120)
            if let np = r.result?["path"] as? String {
                done += 1
                if it.path == root { newRoot = np }
            } else {
                errors.append("\u{201C}\(TQC.base(it.path))\u{201D}: \(r.message ?? "not renamed")")
            }
        }
        App.log.info("TQC-7 renamed \(done) of \(items.count) item(s)\(errors.isEmpty ? "" : ", \(errors.count) failed")")
        let folders = Array(Set(items.map { TQC.dir($0.path) }))
        PluginKit.shared.foldersChanged(folders)
        return (errors, newRoot)
    }

    /// alpha.131 (user): a raw, its camera JPGs and its sidecar keep one name - renaming one of them renames
    /// the others the same way (they keep their own endings: ".JPG", ".NEF.xmp").
    private func withGroupMates(_ items: [(path: String, name: String)]) -> [(path: String, name: String)] {
        guard let r = result else { return items }
        var groupOf: [String: TQCRawItem] = [:]
        for raw in r.raws {
            groupOf[raw.path] = raw
            for j in raw.jpgs { groupOf[j] = raw }
            if let sc = raw.sidecar { groupOf[sc] = raw }
        }
        var out = items
        var taken = Set(items.map { $0.path })
        for it in items {
            guard let raw = groupOf[it.path] else { continue }
            let rawBase = TQC.baseNoExt(TQC.base(raw.path))
            let oldName = TQC.base(it.path)
            guard oldName.lowercased().hasPrefix(rawBase.lowercased()) else { continue }
            let ending = String(oldName.dropFirst(rawBase.count))
            guard it.name.lowercased().hasSuffix(ending.lowercased()), it.name.count > ending.count else { continue }
            let newBase = String(it.name.dropLast(ending.count))
            for m in [raw.path] + raw.jpgs + (raw.sidecar.map { [$0] } ?? []) where !taken.contains(m) {
                let mn = TQC.base(m)
                guard mn.lowercased().hasPrefix(rawBase.lowercased()) else { continue }
                taken.insert(m)
                out.append((path: m, name: newBase + String(mn.dropFirst(rawBase.count))))
            }
        }
        return out
    }

    private func doRenames(_ itemsIn: [(path: String, name: String)]) {
        let items = withGroupMates(itemsIn)
        let root = self.root
        runFix("Renaming") { [weak self] in
            let r: (errors: [String], newRoot: String?) = self?.renameAll(items, root: root) ?? (errors: [], newRoot: nil)
            if let nr = r.newRoot { DispatchQueue.main.sync { self?.jobMoved(to: nr) } }
            if r.errors.isEmpty { return nil }
            return "Some items could not be renamed (nothing else was changed):\n\n" + r.errors.prefix(10).joined(separator: "\n")
                + (r.errors.count > 10 ? "\n\u{2026} and \(r.errors.count - 10) more (the log has them all)" : "")
        }
    }

    @objc private func renameAllNames(_ sender: Any?) {
        guard let r = result, let issue = r.issues["name:all"], let items = issue.data["items"] as? [[String: Any]], !items.isEmpty else { return }
        var pv = items.prefix(15).map { "\(TQC.base($0["path"] as? String ?? "")) \u{2192} \($0["proposed"] as? String ?? "")" }.joined(separator: "\n")
        if items.count > 15 { pv += "\n\u{2026} and \(items.count - 15) more" }
        guard ask("Rename \(items.count) item(s)?\n\n" + pv, "Rename") else { return }
        doRenames(items.map { (path: $0["path"] as? String ?? "", name: $0["proposed"] as? String ?? "") })
    }

    @objc private func renameSelectedItem(_ sender: Any?) {
        guard pickedRow < fixItems.count, let f = nameField, let path = fixItems[pickedRow]["path"] as? String else { return }
        let nn = TQC.strip(f.stringValue)
        if nn.isEmpty || nn == TQC.base(path) { return }
        doRenames([(path: path, name: nn)])
    }

    @objc private func renameJobFolder(_ sender: Any?) {
        guard let f = jobField else { return }
        let nn = TQC.strip(f.stringValue)
        if nn.isEmpty || nn == TQC.base(root) { return }
        guard ask("Rename the job folder \u{201C}\(TQC.base(root))\u{201D} to \u{201C}\(nn)\u{201D}?", "Rename") else { return }
        doRenames([(path: root, name: nn)])
    }

    /// TQC field label -> the field PhotoLab writes.
    /// TQC field label -> PhotoLab's field name (host.meta.write).
    private static let writable: [String: String] = ["Description/Caption": "caption", "Headline": "headline", "Keywords": "keywords",
                                                     "Copyright": "copyright", "Rights Usage Terms": "usageTerms",
                                                     "Title/Object Name": "title", "Event": "event"]

    private func write(_ itemsIn: [(image: String, change: [String: String])], what: String) -> String? {
        // alpha.131 (user): a fix to a raw goes to its camera JPGs too (one picture; the sidecar is written with the raw).
        var items = itemsIn
        if let r = result {
            var jpgsOf: [String: [String]] = [:]
            for raw in r.raws where !raw.jpgs.isEmpty { jpgsOf[raw.path] = raw.jpgs }
            var seen = Set(itemsIn.map { $0.image })
            for it in itemsIn {
                for j in jpgsOf[it.image] ?? [] where seen.insert(j).inserted { items.append((image: j, change: it.change)) }
            }
        }
        if items.isEmpty { return "Nothing needed changing (the files may have been changed meanwhile). Rescan to see their state." }
        // PhotoLab writes (its checked metadata writer, where its settings say: sidecar and/or inside the raw).
        let reply = PluginKit.shared.callAndWait("host.meta.write", ["items": items.map { ["path": $0.image, "set": $0.change] }], timeout: 3600)
        guard let r = reply.result else { return "PhotoLab did not write: " + (reply.message ?? "no answer") + ". Nothing was changed." }
        let done = (r["done"] as? [String] ?? []).count, failed = (r["failed"] as? [Any] ?? []).count
        App.log.info("TQC-8 \(what): \(done) of \(items.count) picture(s) written\(failed == 0 ? "" : ", \(failed) failed")")
        if failed == 0 && (r["cancelled"] as? Bool) != true { return nil }
        return r["summary"] as? String ?? "\(failed) picture(s) could not be written."
    }

    /// alpha.131: Turnover QC's field labels -> PhotoLab's fields, for "Make them match".
    private static let syncFields: [String: String] = {
        var d: [String: String] = [
            "Featured Org. Name": "featuredOrg", "Description/Caption": "caption", "Description Writers": "captionWriter",
            "Headline": "headline", "Keywords": "keywords", "Persons Shown": "personsShown", "Creator/Photographer": "creator",
            "Copyright": "copyright", "Rights Usage Terms": "usageTerms", "Title/Object Name": "title",
            "Contact Address": "contactAddress", "Contact City": "contactCity", "Contact State": "contactState",
            "Contact ZIP": "contactZip", "Contact Country": "contactCountry", "Contact Emails": "contactEmail",
            "Contact Phones": "contactPhone", "Event": "event", "City": "city", "Location": "location",
            "State/Province": "state", "Country": "country", "ISO Country Code": "countryCode",
        ]
        let members: [(String, String, String)] = [("Sublocation", "lcSublocation", "lsSublocation"), ("City", "lcCity", "lsCity"),
                                                   ("State/Province", "lcState", "lsState"), ("Country", "lcCountry", "lsCountry"),
                                                   ("Country Code", "lcCountryCode", "lsCountryCode")]
        let created = TQCConfig.locationCreatedLabel + TQCScanner.sep
        let shown = TQCConfig.locationShownLabel + " (row 1)" + TQCScanner.sep
        for (m, lc, ls) in members {
            d[created + m] = lc
            d[shown + m] = ls
        }
        return d
    }()

    /// alpha.131 (user): each raw / camera JPG pair gets the values of whichever was changed last (S6).
    @objc private func syncPairs(_ sender: Any?) {
        guard let i = current, let r = result, let pairs = i.data["items"] as? [[String: Any]], !pairs.isEmpty else { return }
        guard ask("Make \(pairs.count) camera JPG(s) and their raws match? Each pair gets the values of the one changed last, empty fields included.", "Make Them Match") else { return }
        var items: [(image: String, change: [String: String])] = []
        var notFixable = Set<String>()
        for pr in pairs {
            guard let raw = pr["raw"] as? String, let jpg = pr["jpg"] as? String,
                let rm = r.meta[raw], let jm = r.jpgMeta[jpg] else { continue }
            let rawNewer = (pr["newer"] as? String) != "jpg"
            let from = rawNewer ? rm : jm
            var ch: [String: String] = [:]
            for label in pr["fields"] as? [String] ?? [] {
                if label.hasPrefix("Supp Cat ") {
                    ch["suppCategories"] = TQCScanner.suppCatList(from.rec).joined(separator: "; ")
                } else if let mf = TurnoverQCWindow.syncFields[label] {
                    ch[mf] = from.fields[label] ?? ""
                } else {
                    notFixable.insert(label)
                }
            }
            if !ch.isEmpty { items.append((image: rawNewer ? jpg : raw, change: ch)) }
        }
        let note = notFixable.isEmpty ? nil : "These fields can\u{2019}t be written from here and were left as they are: " + notFixable.sorted().joined(separator: ", ") + ". Fix them in Photo Mechanic."
        runFix("Making raws and JPGs match") { [weak self] in
            let p = self?.write(items, what: "raw and JPG made to match")
            return note.map { (p.map { $0 + "\n\n" } ?? "") + $0 } ?? p
        }
    }

    @objc private func replaceTypo(_ sender: Any?) {
        guard let i = current, let r = result, let c = combo else { return }
        let old = i.data["word"] as? String ?? ""
        let nw = TQC.strip(c.stringValue)
        if nw.isEmpty || nw == old { return }
        guard ask("Replace \u{201C}\(old)\u{201D} with \u{201C}\(nw)\u{201D} in \(i.files.count) file(s)?", "Replace") else { return }
        let fields = i.data["fields"] as? [String] ?? []
        var items: [(image: String, change: [String: String])] = []
        var skipped = 0
        for path in i.data["paths"] as? [String] ?? [] {
            guard let fm = r.meta[path] else { continue }
            var ch: [String: String] = [:]
            for label in fields {
                guard let mf = TurnoverQCWindow.writable[label], let spec = TQCConfig.fields.first(where: { $0.label == label }) else { continue }
                for src in spec.sources {
                    guard let (tag, member, idx) = TQCScanner.parseSource(src), member.isEmpty, idx < 0,
                        let v = fm.rec[tag], !(v is NSNull) else { continue }
                    let nv = TQC.replaceWord(in: v, old: old, new: nw)
                    if let a = nv as? [Any] {
                        let vals = a.map { TQC.str($0) }
                        if vals != ((v as? [Any]) ?? [v]).map({ TQC.str($0) }) {
                            // A list item with a comma or semicolon would be split in two: left for Photo Mechanic.
                            if vals.contains(where: { $0.contains(",") || $0.contains(";") }) { skipped += 1 } else { ch[mf] = vals.joined(separator: "; ") }
                        }
                    } else if TQC.str(nv) != TQC.str(v) {
                        ch[mf] = TQC.str(nv)
                    }
                    break
                }
            }
            if !ch.isEmpty { items.append((image: path, change: ch)) }
        }
        ignoreWords.remove(old.lowercased())
        let note = skipped == 0 ? nil : "\(skipped) list field(s) were left as they are: an item in them has a comma or semicolon, which PhotoLab would split in two. Replace the word there in Photo Mechanic."
        runFix("Replacing \u{201C}\(old)\u{201D}") { [weak self] in
            let p = self?.write(items, what: "spelling replaced")
            return note.map { (p.map { $0 + "\n\n" } ?? "") + $0 } ?? p
        }
    }

    @objc private func addToDictionary(_ sender: Any?) {
        guard let i = current else { return }
        let w = i.data["word"] as? String ?? ""
        // The app's dictionary file is written by PhotoLab (the plugin changes no file itself).
        let ok = TQCEngine.spell().addToDictionary(w) { text, path in
            var done = false
            let sem = DispatchSemaphore(value: 0)
            PluginKit.shared.call("host.sharedText.append", ["path": path, "text": text]) { r in done = r.result != nil; sem.signal() }
            _ = sem.wait(timeout: .now() + 10)
            return done
        }
        App.log.info(ok ? "TQC-9 a word added to the dictionary" : "W-TQC-2 the dictionary could not be written")
        if !ok { inform("Not added to the dictionary", "The Turnover QC app's dictionary file could not be written. The word counts as spelled correctly for this job. Nothing else was changed.") }
        ignoreWords.insert(w.lowercased())
        resolve([i], ok ? "Added to dictionary" : "Spelled correctly")
    }

    @objc private func replaceSuppCat(_ sender: Any?) { fixSuppCat(insert: false) }
    @objc private func insertSuppCat(_ sender: Any?) { fixSuppCat(insert: true) }

    private func fixSuppCat(insert: Bool) {
        guard let i = current, let r = result, let c = combo else { return }
        let value = TQC.strip(c.stringValue)
        let pos = i.data["position"] as? Int ?? 1
        if value.isEmpty { return }
        let rules = TQCSettings.load()["supp_cat_1"] as? [String: Any] ?? [:]
        if TQCConfig.suppCatsValidated.contains(pos), let problem = TQCSuppCat.validate(value, rules: rules) {
            inform("Not an accepted category", "\u{201C}\(value)\u{201D} \(problem.text).\n\nIf this is a new category that should be accepted, add it in the Turnover QC app's Settings first. Nothing was changed.")
            return
        }
        let how = insert ? "insert \u{201C}\(value)\u{201D} as Supp Cat \(pos) (the existing ones move down one place)" : "set Supp Cat \(pos) to \u{201C}\(value)\u{201D}"
        guard ask("In \(i.files.count) file(s), \(how)?", insert ? "Insert" : "Update files") else { return }
        if value.contains(",") || value.contains(";") {
            inform("Can\u{2019}t write this category here", "A Supp Cat with a comma or semicolon would be split in two by PhotoLab. Set it in Photo Mechanic, then Rescan. Nothing was changed.")
            return
        }
        var items: [(image: String, change: [String: String])] = []
        var skipped = 0
        for path in i.data["paths"] as? [String] ?? [] {
            guard let fm = r.meta[path] else { continue }
            let lst = TQCScanner.suppCatList(fm.rec)
            if lst.contains(where: { $0.contains(",") || $0.contains(";") }) { skipped += 1; continue }
            var ch: [String: String] = [:]
            ch["suppCategories"] = TQC.suppCatsAfterFix(lst, position: pos, value: value, insert: insert).joined(separator: "; ")
            items.append((image: path, change: ch))
        }
        let note = skipped == 0 ? nil : "\(skipped) file(s) were left as they are: one of their Supp Cats has a comma or semicolon, which PhotoLab would split in two. Fix those in Photo Mechanic."
        runFix("Updating Supp Cat \(pos)") { [weak self] in
            let p = self?.write(items, what: "Supp Cat \(pos) written")
            return note.map { (p.map { $0 + "\n\n" } ?? "") + $0 } ?? p
        }
    }
    @objc private func spelledCorrectly(_ sender: Any?) {
        guard let i = current else { return }
        ignoreWords.insert((i.data["word"] as? String ?? "").lowercased())
        resolve([i], "Spelled correctly")
    }
    @objc private func orphanKeep(_ sender: Any?) { orphanChoose("keep") }
    @objc private func orphanDelete(_ sender: Any?) { orphanChoose("delete") }
    private func orphanChoose(_ c: String) {
        guard let i = current else { return }
        for p in i.data["paths"] as? [String] ?? [] { orphanChoice[p] = c }
        resolve([i], c == "keep" ? "Keep" : "Delete during archive prep")
    }
    @objc private func undoIssue(_ sender: Any?) {
        guard let i = current else { return }
        i.reopen()
        memory.removeValue(forKey: i.key)
        if i.kind == "orphan" { for p in i.data["paths"] as? [String] ?? [] { orphanChoice.removeValue(forKey: p) } }
        if i.kind == "typo" { ignoreWords.remove((i.data["word"] as? String ?? "").lowercased()) }
        refreshChrome()
        select(i)
    }
    @objc private func confirmAllEmpty(_ sender: Any?) {
        guard let r = result else { return }
        resolve(r.issues(ofKind: "empty").filter { !$0.resolved }, "Confirmed intentionally empty")
    }
    @objc private func allSpelledCorrectly(_ sender: Any?) {
        guard let r = result else { return }
        let open = r.issues(ofKind: "typo").filter { !$0.resolved }
        for i in open { ignoreWords.insert((i.data["word"] as? String ?? "").lowercased()) }
        resolve(open, "Spelled correctly")
    }
    @objc private func confirmAllOfKind(_ sender: Any?) {
        guard let r = result, let k = currentKind else { return }
        resolve(r.issues(ofKind: k).filter { !$0.resolved }, "Confirmed")
    }

    // MARK: Showing files

    @objc private func showFile(_ sender: Any?) {
        guard let t = fileTable, t.clickedRow >= 0, t.clickedRow < filePaths.count else { return }
        reveal(filePaths[t.clickedRow])
    }

    private func reveal(_ path: String) {
        // PhotoLab opens the folder with the file selected.
        PluginKit.shared.call("host.reveal", ["path": path]) { _ in }
    }

    @objc private func showJob(_ sender: Any?) {
        PluginKit.shared.call("host.reveal", ["path": root]) { _ in }
    }

    /// alpha.59: this job's paperwork (the app's Paperwork tab).
    @objc private func openPaperwork(_ sender: Any?) {
        TQCPaperworkWindow.show(loading: root)
    }
}

/// A flipped document view (the detail starts at the top).
private final class TQCFlippedView: NSView {
    override var isFlipped: Bool { return true }
}
