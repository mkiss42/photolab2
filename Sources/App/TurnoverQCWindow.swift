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
        let s = TQCSpell(wordList: Bundle.main.path(forResource: "tqc-words", ofType: "txt"))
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

    /// ExifTool, as the app read: -json -struct -G1 for XMP and IPTC, 20 files at a time, in parallel.
    static func readExif(_ files: [String], progress: @escaping (Int, Int) -> Void, stop: @escaping () -> Bool) -> [String: [String: Any]] {
        var jobs: [([String], String)] = []
        let png = files.filter { $0.lowercased().hasSuffix(".png") }, other = files.filter { !$0.lowercased().hasSuffix(".png") }
        for i in stride(from: 0, to: other.count, by: 20) { jobs.append((Array(other[i..<min(i + 20, other.count)]), "-fast2")) }
        for i in stride(from: 0, to: png.count, by: 20) { jobs.append((Array(png[i..<min(i + 20, png.count)]), "-fast")) }
        var result: [String: [String: Any]] = [:]
        let lock = NSLock()
        var done = 0
        let workers = max(1, min(ExifToolPool.count, 4))
        let q = OperationQueue()
        q.maxConcurrentOperationCount = workers
        for (chunk, flag) in jobs {
            q.addOperation {
                if stop() { return }
                let data = ExifTool.runBatch(["-json", "-struct", "-G1", "-a", "-XMP:all", "-IPTC:all", flag], files: chunk,
                                             timeout: 60 + Double(chunk.count) * 3)
                var got: [String: [String: Any]] = [:]
                if let d = data, let arr = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [Any] {
                    for case let rec as [String: Any] in arr { got[TQC.normPath(TQC.str(rec["SourceFile"]))] = rec }
                }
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

    /// Right-click > Turnover QC: the job folder(s) of these paths (found in the background).
    static func open(for paths: [String], from window: NSWindow?) {
        DispatchQueue.global(qos: .userInitiated).async {
            var roots: [String] = []
            for p in paths { if let r = TQCScanner.jobRoot(for: p), !roots.contains(r) { roots.append(r) } }
            DispatchQueue.main.async {
                if roots.isEmpty {
                    let a = ThemedAlert()
                    a.messageText = "Not a job folder"
                    a.informativeText = "Turnover QC checks a job folder: the one that contains \u{201C}\(TQCConfig.rawsFolder)\u{201D} and \u{201C}\(TQCConfig.selectsFolder)\u{201D}. Right-click a job folder (or one of the pictures in it). Nothing was changed."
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

    private let root: String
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
        archiveButton = NSButton(title: "Prepare for Archive", target: nil, action: nil)
        archiveButton.isEnabled = false
        archiveButton.toolTip = "Prepare for Archive comes in a later PhotoLab version (for now, use the Turnover QC app)"

        for v in [header, subtitle, countsLine, pill, leftScroll, detailScroll, progressBar, statusLine, rescanButton, stopButton, showJob, archiveButton] as [NSView] {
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
            statusLine.trailingAnchor.constraint(lessThanOrEqualTo: showJob.leadingAnchor, constant: -10),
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
        if scanning { return }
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
            ExifToolPool.shared.hold("turnover-qc")
            defer { ExifToolPool.shared.release("turnover-qc") }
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
        if let key = selectedKey, let i = r.issues[key] { select(i) } else if let first = r.openIssues.first { select(first) } else { summaryDetail() }
    }

    private func refreshChrome() {
        guard let r = result else { return }
        let open = r.openIssues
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

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = NSTextField(labelWithString: row < fileLines.count ? fileLines[row] : "")
        t.font = NSFont.systemFont(ofSize: 11)
        t.lineBreakMode = .byTruncatingMiddle
        t.toolTip = row < filePaths.count ? filePaths[row] : nil
        return t
    }

    private func showIssue(_ i: TQCIssue) {
        clearDetail()
        let tm = ThemeManager.shared
        add(eyebrow(TQCScanner.kindTitle(i.kind)))
        add(label(i.title, size: 17, bold: true), gap: 4)
        add(label(i.message), gap: 8)
        add(statusText(i), gap: 12)
        let parent = TQC.dir(root)
        if i.kind == "typo" {
            if i.data["suggestions"] == nil { i.data["suggestions"] = TQCEngine.spell().suggestions(i.data["word"] as? String ?? "") }
            if let sugg = i.data["suggestions"] as? [String], !sugg.isEmpty {
                add(label("Suggestions: " + sugg.joined(separator: ", "), color: tm.secondaryText), gap: 8)
            }
        }
        if i.kind == "name", let items = i.data["items"] as? [[String: Any]] {
            add(eyebrow("Current name  \u{2192}  suggested name  \u{00B7}  double-click to show it in PhotoLab"), gap: 18)
            filesBox(lines: items.map { "\(TQC.base($0["path"] as? String ?? ""))  \u{2192}  \($0["proposed"] as? String ?? "")" },
                     paths: items.map { $0["path"] as? String ?? "" })
        } else if i.kind == "pathlen", let items = i.data["items"] as? [[String: Any]] {
            add(eyebrow("Length (over)  \u{00B7}  path  \u{00B7}  double-click to show it in PhotoLab"), gap: 18)
            filesBox(lines: items.map { "\($0["length"] ?? 0) (+\($0["over"] ?? 0))   \(TQC.relPath($0["path"] as? String ?? "", parent))" },
                     paths: items.map { $0["path"] as? String ?? "" })
        } else if !i.files.isEmpty {
            add(eyebrow("Affected files (\(i.files.count))  \u{00B7}  double-click to show it in PhotoLab"), gap: 18)
            filesBox(lines: i.files, paths: i.files.map { TQC.join(parent, $0) })
        }
        var buttons: [NSButton] = []
        let confirmable = ["empty", "sidecar", "orphan", "read", "structure", "typo"]
        if i.resolved {
            if confirmable.contains(i.kind) { buttons.append(button("Undo", #selector(undoIssue(_:)))) }
        } else {
            switch i.kind {
            case "empty":
                buttons.append(button("Confirm: intentionally empty", primary: true, #selector(confirmEmpty(_:))))
                add(label("Or fill in the field in Photo Mechanic, save, and Rescan.", color: tm.secondaryText), gap: 12)
            case "typo":
                buttons.append(button("Spelled correctly", primary: true, #selector(spelledCorrectly(_:))))
                add(label("Spelled correctly keeps the word for this job. Replacing it in the files and adding it to the app's dictionary come with the next PhotoLab version; for now fix it in Photo Mechanic and Rescan.", color: tm.secondaryText), gap: 12)
            case "orphan":
                buttons.append(button("Keep them", primary: true, #selector(orphanKeep(_:))))
                buttons.append(button("Delete during archive prep", #selector(orphanDelete(_:))))
            case "sidecar", "read", "structure":
                buttons.append(button("Confirm: this is expected", primary: true, #selector(confirmExpected(_:))))
            case "fill":
                buttons.append(button("Rescan", #selector(rescan(_:))))
                add(label("Placeholders can\u{2019}t be confirmed away \u{2014} replace the text in Photo Mechanic, then Rescan.", color: tm.secondaryText), gap: 12)
            default:
                buttons.append(button("Rescan", #selector(rescan(_:))))
                add(label("Fix it in Photo Mechanic (or rename in PhotoLab), then Rescan. Fixing it right here comes with the next PhotoLab version.", color: tm.secondaryText), gap: 12)
            }
        }
        if !buttons.isEmpty { add(row(buttons), gap: 16) }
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
        add(label("Prepare for Archive comes with a later PhotoLab version; until then, use the Turnover QC app for that step.", color: ThemeManager.shared.secondaryText))
    }

    @objc private func confirmEmpty(_ sender: Any?) { if let i = current { resolve([i], "Confirmed intentionally empty") } }
    @objc private func confirmExpected(_ sender: Any?) { if let i = current { resolve([i], "Confirmed") } }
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
        guard let c = (NSApp.delegate as? AppDelegate)?.newWindow(path: Paths.parent(path)), let p = c.panes.first else { return }
        p.navigate(to: Paths.parent(path), select: [path], addHistory: false)
    }

    @objc private func showJob(_ sender: Any?) {
        _ = (NSApp.delegate as? AppDelegate)?.newWindow(path: root)
    }
}

/// A flipped document view (the detail starts at the top).
private final class TQCFlippedView: NSView {
    override var isFlipped: Bool { return true }
}
