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
                    a.informativeText = "Turnover checks a job folder: the one that contains \u{201C}\(TQCConfig.rawsFolder)\u{201D} and \u{201C}\(TQCConfig.selectsFolder)\u{201D}. Drop a job folder (or one of the pictures in it). Nothing was changed."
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
    private var archiveButton: NSButton!       // alpha.147: Turnover Settings... (Archive Job is part of the workflow)
    private var routerButton: NSButton!
    // alpha.147 (user): the guided workflow (TurnoverFlow.swift; the steps in the extension at the end)
    fileprivate enum FlowStep { case fixing, choose, manual, pickSelects, confirmDest, confirmArchive, ready, turningOver, askIngest, ingestDone, askBasics, basicsDone, archiveReady, archiving, archivedDone, printReady, printing, finished }
    fileprivate var flowStep = FlowStep.fixing
    fileprivate var flowDest: (elvis: Bool, folder: String)?
    fileprivate var flowPaperwork: [String: Any]?
    fileprivate var flowPaperworkError: String?
    fileprivate var flowPaperworkWaiters: [() -> Void] = []
    fileprivate var flowPaperworkReading = false
    fileprivate var flowCopyCall = 0
    fileprivate var flowCopyStop = PluginAtomicInt()
    fileprivate let flowBar = NSView()
    fileprivate let flowTitle = NSTextField(labelWithString: "")
    fileprivate let flowHint = NSTextField(labelWithString: "")
    fileprivate let flowButtons = NSStackView()
    fileprivate var flowCancel: NSButton!
    fileprivate let flowDrop = TQCDropView(frame: NSRect(x: 0, y: 0, width: 200, height: 52))
    // alpha.148 (user): after Job OK the workflow takes the window over - a dialog in the middle, the rest darkened
    fileprivate let flowShade = TQCFlowShade()
    fileprivate let flowPanel = NSView()
    fileprivate let panelStep = NSTextField(labelWithString: "")
    fileprivate let panelTitle = NSTextField(labelWithString: "")
    fileprivate let panelHint = NSTextField(wrappingLabelWithString: "")
    fileprivate let panelStatus = NSTextField(wrappingLabelWithString: "")
    fileprivate let panelProgress = NSProgressIndicator()
    fileprivate let panelButtons = NSStackView()
    fileprivate var panelCancel: NSButton!
    fileprivate var flowMirror: Timer?
    fileprivate var flowLeaving = false
    // alpha.158 (user): Route to Elvis with 02 Selects' subfolders - ticked in the dialog
    fileprivate var flowSelects: TQCFlow.SelectsContents?
    fileprivate var flowLooseBox: NSButton?
    fileprivate var flowSubBoxes: [(String, NSButton)] = []
    // alpha.160 (user): "Confirm Destination" before Route to Elvis
    fileprivate var flowPending: (paths: [String], subs: [[String: Any]])?
    fileprivate var flowDestText = ""
    fileprivate var flowDestStart = "/"
    fileprivate var flowDestBusy = false
    fileprivate var flowDestShortcut = false
    fileprivate var flowArchiveFolder: String?
    fileprivate let panelPickScroll = NSScrollView()
    fileprivate let panelPickList = TQCFlippedStack()
    fileprivate var flowPrintedName = ""
    fileprivate var flowBasicsPackage = false
    fileprivate var flowBasicsStatus = ""
    fileprivate var flowBasicsBusy = false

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
        w.title = "Turnover \u{2013} \(Paths.lastComponent(root))"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 760, height: 460)
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// alpha.148: during the workflow the close button is the same as Cancel.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if flowLeaving || flowStep == .fixing || flowStep == .finished { return true }
        return flowConfirmLeave()
    }

    func windowWillClose(_ notification: Notification) {
        stopFlag.value = 1
        flowMirror?.invalidate()
        flowMirror = nil
        flowStopRunning()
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
        archiveButton = NSButton(title: "Settings\u{2026}", target: self, action: #selector(flowSettings(_:)))
        archiveButton.toolTip = "Turnover's settings: what is turned over, File Router's zones for Elvis and the archive, the Basics Dashboard's address"
        routerButton = NSButton(title: "File Router", target: self, action: #selector(openFileRouter(_:)))
        routerButton.toolTip = "File Router's drop zones (the same as the File Router plugin)"
        buildFlowBar()

        for v in [header, subtitle, countsLine, pill, flowBar, leftScroll, detailScroll, progressBar, statusLine, rescanButton, stopButton, showJob, paperwork, routerButton, archiveButton] as [NSView] {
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
            flowBar.topAnchor.constraint(equalTo: countsLine.bottomAnchor, constant: 10),
            flowBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            flowBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            flowBar.heightAnchor.constraint(equalToConstant: 64),
            leftScroll.topAnchor.constraint(equalTo: flowBar.bottomAnchor, constant: 10),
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
            statusLine.trailingAnchor.constraint(lessThanOrEqualTo: routerButton.leadingAnchor, constant: -10),
            routerButton.trailingAnchor.constraint(equalTo: paperwork.leadingAnchor, constant: -8),
            routerButton.centerYAnchor.constraint(equalTo: archiveButton.centerYAnchor),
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
        buildFlowTakeover(in: content)
        renderFlow()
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
        renderFlow()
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
                    s.renderFlow()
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
        renderFlow()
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
            case "stars":
                buttons.append(button("Rescan", primary: true, #selector(rescan(_:))))
                add(label("Give the selected shots 3 stars in PhotoLab (02 Selects, select them, press 3), then Rescan. This can\u{2019}t be confirmed away: the next steps count the 3-star pictures.", color: tm.secondaryText), gap: 12)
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
        add(label("Click Job OK (above) to turn the job over: to an Elvis collection or a folder, then the dashboards, then the archive.", color: ThemeManager.shared.secondaryText))
        if flowStep == .fixing { add(row([button("Job OK", primary: true, #selector(flowJobOK(_:)))]), gap: 16) }
    }

    // MARK: Prepare for Archive (alpha.50)

    private var prepared = false

    @objc func prepareForArchive(_ sender: Any?) {
        guard let r = result, r.openIssues.isEmpty, !busy, !scanning else { NSSound.beep(); return }
        let orphanDelete = orphanChoice.filter { $0.value == "delete" }.map { $0.key }.sorted()
        busy = true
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
                    if s.flowStep == .archiving { s.flowStep = .archiveReady }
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
        flowPrepared(cancelled: emb.cancelled, problems: emb.failed.count + removeFailed.count)
    }

    @objc private func confirmEmpty(_ sender: Any?) { if let i = current { resolve([i], "Confirmed intentionally empty") } }
    @objc private func confirmExpected(_ sender: Any?) { if let i = current { resolve([i], "Confirmed") } }
    @objc private func confirmNoSidecar(_ sender: Any?) { if let i = current { resolve([i], "Archive without a sidecar") } }

    // MARK: Fixes in the files (alpha.49) - through PhotoLab's checked file layer, never on the main thread

    private func ask(_ message: String, _ ok: String) -> Bool {
        let a = ThemedAlert()
        a.messageText = "Turnover"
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
        window?.title = "Turnover \u{2013} \(Paths.lastComponent(newRoot))"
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

// MARK: - alpha.147 (user): the guided workflow - Job OK, turnover, dashboards, archive (TurnoverFlow.swift)

extension TurnoverQCWindow {
    fileprivate func buildFlowBar() {
        let tm = ThemeManager.shared
        flowBar.wantsLayer = true
        flowBar.layer?.cornerRadius = 8
        flowBar.layer?.borderWidth = 1
        flowBar.layer?.borderColor = NSColor.gridColor.cgColor
        flowTitle.font = NSFont.boldSystemFont(ofSize: 15)
        flowTitle.textColor = tm.text
        flowTitle.lineBreakMode = .byTruncatingTail
        flowHint.font = NSFont.systemFont(ofSize: 12)
        flowHint.textColor = tm.secondaryText
        flowHint.lineBreakMode = .byTruncatingMiddle
        flowButtons.orientation = .horizontal
        flowButtons.spacing = 8
        flowCancel = NSButton(title: "Cancel", target: self, action: #selector(flowCancelPressed(_:)))
        flowCancel.bezelStyle = .rounded
        flowCancel.toolTip = "Leave the workflow for this job (what is done stays done)"
        for v in [flowTitle, flowHint, flowButtons, flowCancel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            flowBar.addSubview(v)
        }
        flowTitle.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 250), for: .horizontal)
        flowHint.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        NSLayoutConstraint.activate([
            flowTitle.leadingAnchor.constraint(equalTo: flowBar.leadingAnchor, constant: 14),
            flowTitle.topAnchor.constraint(equalTo: flowBar.topAnchor, constant: 11),
            flowTitle.trailingAnchor.constraint(lessThanOrEqualTo: flowButtons.leadingAnchor, constant: -12),
            flowHint.leadingAnchor.constraint(equalTo: flowTitle.leadingAnchor),
            flowHint.topAnchor.constraint(equalTo: flowTitle.bottomAnchor, constant: 3),
            flowHint.trailingAnchor.constraint(lessThanOrEqualTo: flowButtons.leadingAnchor, constant: -12),
            flowCancel.trailingAnchor.constraint(equalTo: flowBar.trailingAnchor, constant: -12),
            flowCancel.centerYAnchor.constraint(equalTo: flowBar.centerYAnchor),
            flowButtons.trailingAnchor.constraint(equalTo: flowCancel.leadingAnchor, constant: -16),
            flowButtons.centerYAnchor.constraint(equalTo: flowBar.centerYAnchor),
        ])
    }

    /// The take-over: a darkening layer over the whole window (it takes every click, scroll and drop) with the
    /// workflow's dialog in the middle. Added last, so it is above everything.
    fileprivate func buildFlowTakeover(in content: NSView) {
        let tm = ThemeManager.shared
        flowShade.translatesAutoresizingMaskIntoConstraints = false
        flowShade.isHidden = true
        content.addSubview(flowShade)
        flowPanel.wantsLayer = true
        flowPanel.layer?.backgroundColor = tm.background.cgColor
        flowPanel.layer?.cornerRadius = 14
        flowPanel.layer?.borderWidth = 1
        flowPanel.layer?.borderColor = NSColor.gridColor.cgColor
        flowPanel.translatesAutoresizingMaskIntoConstraints = false
        flowShade.addSubview(flowPanel)
        panelStep.font = NSFont.boldSystemFont(ofSize: 11)
        panelStep.textColor = tm.secondaryText
        panelTitle.font = NSFont.boldSystemFont(ofSize: 22)
        panelTitle.textColor = tm.text
        panelTitle.lineBreakMode = .byTruncatingTail
        panelHint.font = NSFont.systemFont(ofSize: 13)
        panelHint.textColor = tm.text
        panelHint.preferredMaxLayoutWidth = 612
        panelStatus.font = NSFont.systemFont(ofSize: 12)
        panelStatus.textColor = tm.secondaryText
        panelStatus.preferredMaxLayoutWidth = 612
        panelProgress.style = .bar
        panelProgress.minValue = 0
        panelProgress.maxValue = 1
        panelProgress.isIndeterminate = false
        flowDrop.title = "Drop a folder here"
        flowDrop.subtitle = "or click to choose one \u{2014} the job is copied into it"
        flowDrop.onDrop = { [weak self] paths in self?.flowDroppedFolder(paths) }
        flowDrop.onClick = { [weak self] in self?.flowManual(nil) }
        panelButtons.orientation = .horizontal
        panelButtons.spacing = 10
        panelCancel = NSButton(title: "Cancel", target: self, action: #selector(flowCancelPressed(_:)))
        panelCancel.bezelStyle = .rounded
        panelCancel.keyEquivalent = "\u{1b}"
        panelCancel.toolTip = "Leave the workflow and close this job\u{2019}s window (what is done stays done) - Esc"
        let bottom = NSView()
        for v in [panelCancel, panelButtons] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; bottom.addSubview(v) }
        panelPickList.orientation = .vertical
        panelPickList.alignment = .leading
        panelPickList.spacing = 6
        panelPickList.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        panelPickList.translatesAutoresizingMaskIntoConstraints = false
        panelPickScroll.documentView = panelPickList
        panelPickScroll.hasVerticalScroller = true
        panelPickScroll.autohidesScrollers = true
        panelPickScroll.borderType = .bezelBorder
        panelPickScroll.drawsBackground = false
        panelPickScroll.isHidden = true
        panelPickList.widthAnchor.constraint(equalTo: panelPickScroll.contentView.widthAnchor).isActive = true
        panelPickList.leadingAnchor.constraint(equalTo: panelPickScroll.contentView.leadingAnchor).isActive = true
        panelPickList.topAnchor.constraint(equalTo: panelPickScroll.contentView.topAnchor).isActive = true
        let stack = NSStackView(views: [panelStep, panelTitle, panelHint, panelPickScroll, flowDrop, panelStatus, panelProgress, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: panelStep)
        stack.setCustomSpacing(18, after: panelProgress)
        stack.translatesAutoresizingMaskIntoConstraints = false
        flowPanel.addSubview(stack)
        NSLayoutConstraint.activate([
            flowShade.topAnchor.constraint(equalTo: content.topAnchor),
            flowShade.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            flowShade.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            flowShade.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            flowPanel.centerXAnchor.constraint(equalTo: flowShade.centerXAnchor),
            flowPanel.centerYAnchor.constraint(equalTo: flowShade.centerYAnchor, constant: -20),
            flowPanel.widthAnchor.constraint(equalToConstant: 660),
            stack.topAnchor.constraint(equalTo: flowPanel.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: flowPanel.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: flowPanel.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: flowPanel.trailingAnchor, constant: -24),
            panelHint.widthAnchor.constraint(equalTo: stack.widthAnchor),
            panelStatus.widthAnchor.constraint(equalTo: stack.widthAnchor),
            panelProgress.widthAnchor.constraint(equalTo: stack.widthAnchor),
            flowDrop.widthAnchor.constraint(equalTo: stack.widthAnchor),
            panelPickScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            flowDrop.heightAnchor.constraint(equalToConstant: 74),
            bottom.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 34),
            panelCancel.leadingAnchor.constraint(equalTo: bottom.leadingAnchor),
            panelCancel.centerYAnchor.constraint(equalTo: bottom.centerYAnchor),
            panelButtons.trailingAnchor.constraint(equalTo: bottom.trailingAnchor),
            panelButtons.centerYAnchor.constraint(equalTo: bottom.centerYAnchor),
            panelButtons.leadingAnchor.constraint(greaterThanOrEqualTo: panelCancel.trailingAnchor, constant: 16),
        ])
    }

    /// While the workflow has the window, nothing under the dialog can be used - not even by a key (a default
    /// button in the detail pane): every control outside the dialog is turned off.
    fileprivate func flowLockUnder(_ v: NSView) {
        if v === flowShade { return }
        if let c = v as? NSControl { c.isEnabled = false }
        for sub in v.subviews { flowLockUnder(sub) }
    }

    /// Copies the window's status line and progress into the dialog (the window's own are under the shade).
    fileprivate func flowMirrorStatus() {
        guard !flowShade.isHidden else { return }
        panelStatus.stringValue = statusLine.stringValue
        panelStatus.isHidden = statusLine.stringValue.isEmpty
        panelProgress.isHidden = progressBar.isHidden
        if panelProgress.isIndeterminate != progressBar.isIndeterminate {
            panelProgress.isIndeterminate = progressBar.isIndeterminate
            if progressBar.isIndeterminate { panelProgress.startAnimation(nil) } else { panelProgress.stopAnimation(nil) }
        }
        if !progressBar.isIndeterminate {
            let span = progressBar.maxValue - progressBar.minValue
            panelProgress.doubleValue = span > 0 ? (progressBar.doubleValue - progressBar.minValue) / span : 0
        }
        if let content = window?.contentView { for v in content.subviews { flowLockUnder(v) } }
    }

    /// A big workflow button (the step's main one is the default button: Return presses it).
    fileprivate func flowButton(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.controlSize = .regular
        b.font = NSFont.boldSystemFont(ofSize: primary ? 15 : 13)
        if primary { b.keyEquivalent = "\r" }
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: primary ? 32 : 28).isActive = true
        return b
    }

    /// Shows the step the job is at: its title, a line on what happens, its buttons; Cancel is always there.
    func renderFlow() {
        guard flowCancel != nil, panelCancel != nil else { return }
        for v in flowButtons.arrangedSubviews { flowButtons.removeArrangedSubview(v); v.removeFromSuperview() }
        for v in panelButtons.arrangedSubviews { panelButtons.removeArrangedSubview(v); v.removeFromSuperview() }
        let set = TQCFlowSettings.load()
        let name = Paths.lastComponent(root)
        // alpha.158 (user): the drop area only once Manual Transfer is chosen
        flowDrop.isHidden = !(flowStep == .manual || (flowStep == .ready && flowDest?.elvis == false))
        panelPickScroll.isHidden = flowStep != .pickSelects
        panelCancel.isHidden = flowStep == .finished
        var buttons: [NSButton] = []
        switch flowStep {
        case .fixing:
            let open = result?.openIssues.count ?? 0
            flowTitle.stringValue = "1 \u{00B7} Check and fix the job"
            flowHint.stringValue = scanning ? "Scanning\u{2026}" : (result == nil ? "The job is read first." :
                (open == 0 ? "Everything is resolved. Click Job OK to turn it over." : "Fix or confirm the \(open) item(s) listed, then click Job OK."))
            let b = flowButton("Job OK", #selector(flowJobOK(_:)), primary: true)
            b.isEnabled = result != nil && open == 0 && !busy && !scanning
            b.toolTip = b.isEnabled ? "The job is checked: go on to turning it over" : "Everything listed must be fixed or confirmed first"
            buttons = [b]
        case .choose:
            flowTitle.stringValue = "2 \u{00B7} Where does the job go?"
            flowHint.stringValue = "Route to Elvis Collection sends 02 Selects (you pick its subfolders if it has any). Manual Transfer copies " +
                set.scope.label.lowercased() + "."
            buttons = [flowButton("Settings\u{2026}", #selector(flowSettings(_:))),
                       flowButton("Manual Transfer", #selector(flowManual(_:))),
                       flowButton("Route to Elvis Collection", #selector(flowElvis(_:)), primary: true)]
        case .manual:
            flowTitle.stringValue = "3 \u{00B7} Manual Transfer: where to?"
            flowHint.stringValue = "Drop the folder the job is copied into on the area below, or click Choose Folder\u{2026} to find it."
            buttons = [flowButton("Back", #selector(flowChange(_:))), flowButton("Choose Folder\u{2026}", #selector(flowPickFolder(_:)), primary: true)]
        case .pickSelects:
            let n = flowSelects?.subs.count ?? 0
            flowTitle.stringValue = "3 \u{00B7} What goes to Elvis?"
            flowHint.stringValue = "02 Selects has \(n) subfolder\(n == 1 ? "" : "s"). Tick what to upload. With two or more subfolders ticked, each becomes a collection of its own inside the job\u{2019}s collection; loose files go into the job\u{2019}s collection itself."
            buttons = [flowButton("Back", #selector(flowChange(_:))), flowButton("Upload to Elvis", #selector(flowElvisPicked(_:)), primary: true)]
        case .confirmDest:
            flowTitle.stringValue = "3 \u{00B7} Where it goes in Elvis"
            flowHint.stringValue = flowDestText.isEmpty ? "Working out where the job goes\u{2026}" : flowDestText + "\n\nConfirm Destination"
            if !flowDestText.isEmpty && !flowDestBusy {
                buttons = [flowButton("No", #selector(flowDestNo(_:))), flowButton("Yes", #selector(flowDestYes(_:)), primary: true)]
            }
        case .ready:
            let d = flowDest
            flowTitle.stringValue = "3 \u{00B7} Turnover"
            flowHint.stringValue = d?.elvis == true ? "To Elvis through File Router\u{2019}s \u{201C}\(set.elvisZone)\u{201D} zone" :
                "Copies into \(d?.folder ?? "")"
            buttons = [flowButton("Change\u{2026}", #selector(flowChange(_:))), flowButton("Turnover", #selector(flowTurnover(_:)), primary: true)]
        case .turningOver:
            flowTitle.stringValue = "3 \u{00B7} Turning over\u{2026}"
            flowHint.stringValue = flowDest?.elvis == true ? "File Router is routing it (its window shows each step)." : "PhotoLab is copying it (checked, never over a file)."
        case .askIngest:
            flowTitle.stringValue = "4 \u{00B7} Add to Ingest Dashboard?"
            flowHint.stringValue = "Fills the tracking board\u{2019}s new-job dialog in Chrome with this job\u{2019}s paperwork; you check it and click Apply."
            buttons = [flowButton("No", #selector(flowIngestNo(_:))), flowButton("Yes", #selector(flowIngestYes(_:)), primary: true)]
        case .ingestDone:
            flowTitle.stringValue = "4 \u{00B7} Ingest Dashboard"
            flowHint.stringValue = "Check the new-job dialog in Chrome and click Apply there, then click Done."
            buttons = [flowButton("Fill Again", #selector(flowIngestYes(_:))), flowButton("Done", #selector(flowIngestDone(_:)), primary: true)]
        case .askBasics:
            flowTitle.stringValue = "5 \u{00B7} Add to Basics Dashboard?"
            flowHint.stringValue = "Opens the Stills Basics Dashboard in Chrome with the job name and its 3-star count filled in; you Save there."
            buttons = [flowButton("No", #selector(flowBasicsNo(_:))), flowButton("Yes, just shots", #selector(flowBasicsShots(_:))),
                       flowButton("Yes, shots and package", #selector(flowBasicsBoth(_:)), primary: true)]
        case .basicsDone:
            flowTitle.stringValue = "5 \u{00B7} Basics Dashboard"
            flowHint.stringValue = TQCFlow.basicsMessage(flowBasicsStatus, package: flowBasicsPackage)
                + (flowBasicsStatus == "nofields" ? "\n(Address used: \(set.basicsAddress))" : "") + "\n\nThen click Done."
            buttons = [flowButton("Fill Again", #selector(flowBasicsAgain(_:))), flowButton("Done", #selector(flowBasicsDone(_:)), primary: true)]
        case .archiveReady:
            flowTitle.stringValue = "6 \u{00B7} Archive Job"
            flowHint.stringValue = "Prepare for Archive (sidecars embedded, checked, then to the Trash), then File Router\u{2019}s \u{201C}\(set.archiveZone)\u{201D} zone."
            buttons = [flowButton("Archive Job", #selector(flowArchive(_:)), primary: true)]
        case .confirmArchive:
            flowTitle.stringValue = "6 \u{00B7} Where the job is archived"
            flowHint.stringValue = flowDestText.isEmpty ? "Working out where the job goes\u{2026}" : flowDestText + "\n\nConfirm Destination"
            if !flowDestText.isEmpty && !flowDestBusy {
                buttons = [flowButton("No", #selector(flowArchiveNo(_:))), flowButton("Yes", #selector(flowArchiveYes(_:)), primary: true)]
            }
        case .archiving:
            flowTitle.stringValue = "6 \u{00B7} Archiving\u{2026}"
            flowHint.stringValue = busy ? "Preparing for archive\u{2026}" : "File Router is copying the job to the archive (its window shows each step)."
        case .archivedDone:
            flowTitle.stringValue = "6 \u{00B7} Archived"
            flowHint.stringValue = "Click Done: the job folder is renamed \u{201C}\(TQCFlow.ltoName(name))\u{201D}."
            buttons = [flowButton("Done", #selector(flowArchivedDone(_:)), primary: true)]
        case .printReady:
            flowTitle.stringValue = "7 \u{00B7} Print Paperwork"
            flowHint.stringValue = "Makes the job\u{2019}s paperwork PDF (Turnover, Archive and Alert forms) in your Downloads folder, opens it in Preview and brings up the Print dialog: press Return to print."
            buttons = [flowButton("Skip", #selector(flowPrintSkip(_:))), flowButton("Print Paperwork", #selector(flowPrint(_:)), primary: true)]
        case .printing:
            flowTitle.stringValue = "7 \u{00B7} Making the paperwork\u{2026}"
            flowHint.stringValue = "The PDF goes to your Downloads folder and opens in Preview with the Print dialog."
        case .finished:
            flowTitle.stringValue = "\u{2713} Turnover finished"
            flowHint.stringValue = name + (flowPrintedName.isEmpty ? "" : "\n\nPaperwork: \(flowPrintedName).")
            buttons = [flowButton("Close", #selector(flowClose(_:)), primary: true)]
        }
        // Step 1 (fixing) is the bar above the list; every later step takes the window over.
        let takeover = flowStep != .fixing
        let steps: [FlowStep: Int] = [.choose: 2, .manual: 3, .pickSelects: 3, .confirmDest: 3, .confirmArchive: 6, .ready: 3, .turningOver: 3, .askIngest: 4, .ingestDone: 4, .askBasics: 5,
                                      .basicsDone: 5, .archiveReady: 6, .archiving: 6, .archivedDone: 6, .printReady: 7, .printing: 7]
        // the bar's titles carry their step number ("3 \u{00B7} Turnover"): the dialog shows it on its own line
        var title = flowTitle.stringValue
        if let r = title.range(of: " \u{00B7} ") { title = String(title[r.upperBound...]) }
        if takeover {
            panelStep.stringValue = steps[flowStep].map { "STEP \($0) OF 7  \u{2014}  TURNOVER" } ?? "TURNOVER"
            panelTitle.stringValue = title
            panelHint.stringValue = flowHint.stringValue
            for b in buttons { panelButtons.addArrangedSubview(b) }
            let wasHidden = flowShade.isHidden
            flowShade.isHidden = false
            if wasHidden {
                window?.makeFirstResponder(flowShade)
                flowMirror?.invalidate()
                flowMirror = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.flowMirrorStatus() }
            }
            flowMirrorStatus()
        } else {
            flowShade.isHidden = true
            for b in buttons { flowButtons.addArrangedSubview(b) }
        }
    }

    // MARK: Steps

    @objc fileprivate func flowJobOK(_ sender: Any?) {
        guard flowStep == .fixing else { return }
        guard let r = result, r.openIssues.isEmpty, !busy, !scanning else {
            inform("Not yet", "Everything listed has to be fixed or confirmed before the job can be turned over. Nothing was changed.")
            return
        }
        App.log.info("TQC-20 workflow: job OK")
        flowStep = .choose
        flowReadPaperwork(nil)             // the dashboards need it later: read it now, in the background
        renderFlow()
    }

    @objc fileprivate func flowElvis(_ sender: Any?) {
        guard flowStep == .choose else { return }
        flowDest = (elvis: true, folder: "")
        // alpha.158 (user): 02 Selects with subfolders -> pick them first; without -> straight on (alpha.152: no extra click)
        let root = self.root
        statusLine.stringValue = "Looking at 02 Selects\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            let c = TQCFlow.selectsContents(root, list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] }, isDir: { p in
                var b: ObjCBool = false
                return fm.fileExists(atPath: p, isDirectory: &b) && b.boolValue
            })
            DispatchQueue.main.async {
                guard let s = self, s.flowStep == .choose else { return }
                s.statusLine.stringValue = ""
                guard let c = c else {
                    s.inform("Nothing to turn over", "This job has no \u{201C}\(TQCConfig.selectsFolder)\u{201D} folder, so there is nothing to send to Elvis. Nothing was uploaded.")
                    return
                }
                if c.subs.isEmpty {
                    if c.loose.isEmpty { s.inform("Nothing to turn over", "02 Selects is empty. Nothing was uploaded."); return }
                    s.flowElvisStart(c.loose, subCollections: [])
                    return
                }
                s.flowSelects = c
                s.flowFillPickList(c)
                s.flowStep = .pickSelects
                s.renderFlow()
            }
        }
    }

    /// The checkboxes: 02 Selects' loose files (when there are any), then each subfolder, all ticked.
    fileprivate func flowFillPickList(_ c: TQCFlow.SelectsContents) {
        for v in panelPickList.arrangedSubviews { panelPickList.removeArrangedSubview(v); v.removeFromSuperview() }
        flowSubBoxes = []
        flowLooseBox = nil
        func box(_ title: String) -> NSButton {
            let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            b.state = .on
            b.font = NSFont.systemFont(ofSize: 13)
            b.lineBreakMode = .byTruncatingMiddle
            panelPickList.addArrangedSubview(b)
            return b
        }
        if !c.loose.isEmpty {
            flowLooseBox = box("Files directly in 02 Selects (\(c.loose.count))")
        }
        for sub in c.subs {
            flowSubBoxes.append((sub.path, box("\(sub.name)  (\(sub.files) file\(sub.files == 1 ? "" : "s"))")))
        }
        let rows = CGFloat(panelPickList.arrangedSubviews.count)
        panelPickScroll.removeConstraints(panelPickScroll.constraints.filter { $0.firstAttribute == .height && $0.firstItem === panelPickScroll })
        panelPickScroll.heightAnchor.constraint(equalToConstant: min(240, rows * 24 + 14)).isActive = true
        panelPickList.layoutSubtreeIfNeeded()
        panelPickScroll.contentView.scroll(to: .zero)
    }

    @objc fileprivate func flowElvisPicked(_ sender: Any?) {
        guard flowStep == .pickSelects, let c = flowSelects else { return }
        let loose = flowLooseBox?.state == .on
        let subs = flowSubBoxes.filter { $0.1.state == .on }.map { $0.0 }
        if !loose && subs.isEmpty { inform("Nothing ticked", "Tick what should go to Elvis. Nothing was uploaded."); return }
        let drop = TQCFlow.elvisDrop(c, loose: loose, subs: subs)
        flowElvisStart(drop.paths, subCollections: drop.subCollections)
    }

    /// alpha.160 (user): before Route to Elvis, where the job will go - worked out by File Router from some of the
    /// files' metadata (Supp Cats, date) - with Confirm Destination: Yes / No (No: choose the folder in PhotoLab).
    fileprivate func flowElvisStart(_ paths: [String], subCollections: [[String: Any]]) {
        flowPending = (paths, subCollections)
        flowDestText = ""
        flowDestBusy = false
        flowStep = .confirmDest
        renderFlow()
        let zoneName = TQCFlowSettings.load().elvisZone
        flowWorkOutDestination(zoneName, paths: paths, subs: subCollections.map { TQC.str($0["name"]) }) { [weak self] found, shortcut, lines, start in
            guard let s = self, s.flowStep == .confirmDest else { return }
            guard found else {
                s.flowStep = .choose
                s.renderFlow()
                s.inform("File Router", "File Router on this Mac has no drop zone called \u{201C}\(zoneName)\u{201D}. Set the zone\u{2019}s name in Turnover\u{2019}s Settings. Nothing was uploaded.")
                return
            }
            s.flowDestShortcut = shortcut
            s.flowDestStart = start
            s.flowDestText = lines.joined(separator: "\n")
            App.log.info("TQC-32 workflow: turnover destination previewed")
            s.renderFlow()
        }
    }

    /// alpha.160/161: where a File Router zone would put these paths - an Elvis zone: worked out from some of the
    /// pictures' metadata (Supp Cats, date); a shortcut zone (a folder): its folder plus the dropped folder's name.
    /// `done` on the main thread: (zone found, is a shortcut, lines to show, folder to start a chooser at).
    fileprivate func flowWorkOutDestination(_ zoneName: String, paths: [String], subs: [String],
                                            done: @escaping (Bool, Bool, [String], String) -> Void) {
        statusLine.stringValue = "Working out where it goes\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let settings = FRConfig.load()
            let zone = FRRoute.zoneID(named: zoneName, in: settings).flatMap { id in (settings["zones"] as? [J] ?? []).first { FR.str($0["id"]) == id } }
            var lines: [String] = [], start = "/", shortcut = false
            if let z = zone, FR.str(z["mode"]) == "shortcut" {
                shortcut = true
                let dest = FRConfig.expandLocal(FR.str(z["path"]))
                start = dest
                let fm = FileManager.default
                var isDir: ObjCBool = false
                let there = fm.fileExists(atPath: dest, isDirectory: &isDir) && isDir.boolValue
                for p in paths {
                    let target = (dest as NSString).appendingPathComponent(Paths.lastComponent(p))
                    lines.append(target)
                    if there && fm.fileExists(atPath: target) {
                        lines.append("A folder with that name is already there: File Router asks then (keep both, replace, or skip).")
                    }
                }
                if !there { lines.append("That folder isn\u{2019}t available right now (not mounted?): connect to it, or choose another one with No.") }
            } else if let z = zone {
                var metas: [J] = []
                var sampled = 0
                if FR.str(z["mode"]) == "preset" {
                    metas = [[:]]
                } else {
                    let sample = TurnoverQCWindow.sampleImages(paths, max: 15)
                    sampled = sample.count
                    if let m = try? FRMacServices().readMeta(sample) { metas = Array(m.values) }
                }
                let preview = FREngine.preview(zone: z, settings: settings, metas: metas)
                // alpha.162: a "whole folders" zone puts the dropped folder itself into the folder
                let wholeFolders = FRConfig.uploadKind(z) == "folders"
                let dropped = paths.map { Paths.lastComponent($0) }.joined(separator: ", ")
                if let top = preview.first {
                    start = top.folder
                    for (i, p) in preview.prefix(4).enumerated() {
                        let place = wholeFolders ? p.folder + "/" + dropped : (p.collection.isEmpty ? p.folder : p.folder + "/" + p.collection)
                        lines.append(place + (preview.count > 1 ? "   (\(p.files) of \(sampled) files looked at)" : ""))
                        if i == 0 { for sub in subs { lines.append("      \u{2514} " + sub) } }
                    }
                    if preview.count > 4 { lines.append("\u{2026} and \(preview.count - 4) more places") }
                    if preview.count > 1 { lines.insert("The files point to more than one place:", at: 0) }
                } else {
                    lines.append("File Router can\u{2019}t tell from the files\u{2019} metadata (Supp Cat 1, Supp Cat 2, capture date) where the job goes; it checks every file when it copies and asks then.")
                    lines.append("Yes lets it decide then; No lets you choose the folder now.")
                }
                // alpha.164 (user): whose Elvis login uploads it (a shared station may still have someone else's)
                // alpha.167 (user): uploads go through PhotoLab's Elvis login - whoever is logged in to PhotoLab
                let session = PluginKit.shared.callAndWait("host.elvis.session", [:], timeout: 20).result ?? [:]
                if let who = session["username"] as? String, !who.isEmpty {
                    lines.append("")
                    lines.append("Uploading as \(who)")
                }
            }
            DispatchQueue.main.async {
                self?.statusLine.stringValue = ""
                done(zone != nil, shortcut, lines, start)
            }
        }
    }

    /// No: the folder chosen by hand - a shortcut zone in the folder chooser, an Elvis zone in PhotoLab's Elvis window.
    fileprivate func flowChooseDestination(shortcut: Bool, start: String, what: String, done: @escaping (String?) -> Void) {
        flowDestBusy = true
        renderFlow()
        let job = Paths.lastComponent(root)
        statusLine.stringValue = shortcut ? "" : "Choose the Elvis folder in PhotoLab\u{2019}s window, then click Confirm there."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var folder: String?, failure: String?
            if shortcut {
                folder = PluginKit.shared.choose(["title": "Turnover \u{2014} \(what)", "prompt": "Confirm", "files": false, "folders": true, "start": start,
                                                  "message": "The folder \u{201C}\(job)\u{201D} is copied into."]).first
            } else {
                let r = PluginKit.shared.callAndWait("host.elvis.chooseFolder", ["start": start, "title": "Turnover \u{2014} \(what)",
                    "message": "Where \u{201C}\(job)\u{201D} goes in Elvis (names stay as they are). Select a folder and click Confirm."],
                    timeout: 3600)
                folder = r.result?["path"] as? String
                if r.result == nil { failure = r.message ?? "PhotoLab could not show Elvis." }
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.flowDestBusy = false
                s.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                if folder == nil { s.statusLine.stringValue = failure ?? "No folder chosen."; s.renderFlow() }
                done(folder?.isEmpty == false ? folder : nil)
            }
        }
    }

    /// Up to `max` pictures among the paths (folders read down), spread over them.
    static func sampleImages(_ paths: [String], max: Int) -> [String] {
        let exts = Set(FRConfig.baseExtensions + FRConfig.extendedExtensions)
        var all: [String] = []
        let fm = FileManager.default
        for p in paths {
            var d: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &d) else { continue }
            if !d.boolValue { if exts.contains(FR.ext(FR.base(p))) { all.append(p) }; continue }
            if let en = fm.enumerator(atPath: p) {
                while let rel = en.nextObject() as? String {
                    if all.count >= 5000 { break }
                    if FR.base(rel).hasPrefix(".") { continue }
                    if exts.contains(FR.ext(FR.base(rel))) { all.append(FR.join(p, rel)) }
                }
            }
        }
        if all.count <= max { return all }
        let step = Double(all.count) / Double(max)
        return (0..<max).map { all[Int(Double($0) * step)] }
    }

    @objc fileprivate func flowDestYes(_ sender: Any?) {
        guard flowStep == .confirmDest, !flowDestBusy, let p = flowPending else { return }
        flowRouteToElvis(p.paths, p.subs, folder: nil)
    }

    @objc fileprivate func flowDestNo(_ sender: Any?) {
        guard flowStep == .confirmDest, !flowDestBusy, let p = flowPending else { return }
        flowChooseDestination(shortcut: flowDestShortcut, start: flowDestStart, what: "Choose the Turnover Folder") { [weak self] folder in
            guard let s = self, s.flowStep == .confirmDest, let f = folder else { return }
            App.log.info("TQC-33 workflow: turnover folder chosen by hand")
            s.flowRouteToElvis(p.paths, p.subs, folder: f)
        }
    }

    fileprivate func flowRouteToElvis(_ paths: [String], _ subCollections: [[String: Any]], folder: String?) {
        let set = TQCFlowSettings.load()
        flowStep = .turningOver
        renderFlow()
        App.log.info("TQC-21 workflow: turnover started (Elvis zone, \(paths.count) item(s), \(subCollections.count) sub-collection(s)\(folder == nil ? "" : ", folder chosen"))")
        var options: [String: Any] = ["selects_name": TQCConfig.selectsFolder]      // alpha.163: "Confirm as intentional"
        if !subCollections.isEmpty { options["sub_collections"] = subCollections }
        if let f = folder { options["folder"] = f }
        flowRoute(set.elvisZone, paths, options: options, next: .askIngest, back: .choose, what: "Turnover")
    }

    /// Manual Transfer: the drop area and Choose Folder... (alpha.158: the chooser opens at once, as before).
    @objc fileprivate func flowManual(_ sender: Any?) {
        guard flowStep == .choose || flowStep == .manual || flowStep == .ready else { return }
        flowDest = nil
        flowStep = .manual
        renderFlow()
        flowPickFolder(nil)
    }

    @objc fileprivate func flowPickFolder(_ sender: Any?) {
        guard flowStep == .manual || flowStep == .ready else { return }
        var set = TQCFlowSettings.load()
        let picked = PluginKit.shared.choose(["title": "Manual Transfer", "prompt": "Choose", "message": "The folder the job is copied into",
                                              "files": false, "folders": true, "start": set.lastManualFolder.isEmpty ? NSHomeDirectory() : set.lastManualFolder])
        guard let f = picked.first else { return }
        set.lastManualFolder = f
        set.save()
        flowSetFolder(f)
    }

    fileprivate func flowDroppedFolder(_ paths: [String]) {
        guard flowStep == .manual || flowStep == .ready, let f = paths.first else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var d: ObjCBool = false
            let isDir = FileManager.default.fileExists(atPath: f, isDirectory: &d) && d.boolValue
            DispatchQueue.main.async {
                guard let s = self else { return }
                if !isDir { s.inform("Not a folder", "Drop the folder the job should be copied into. Nothing was changed."); return }
                s.flowSetFolder(f)
            }
        }
    }

    fileprivate func flowSetFolder(_ f: String) {
        let job = TQC.normPath(root), dest = TQC.normPath(f)
        if dest == job || dest.hasPrefix(job + "/") {
            inform("Not inside the job", "The job can\u{2019}t be copied into itself. Choose a folder outside it. Nothing was changed.")
            return
        }
        flowDest = (elvis: false, folder: f)
        flowStep = .ready
        renderFlow()
    }

    @objc fileprivate func flowChange(_ sender: Any?) {
        flowStep = .choose
        renderFlow()
    }

    @objc fileprivate func flowTurnover(_ sender: Any?) {
        guard flowStep == .ready, let d = flowDest, !busy, !scanning else { return }
        let set = TQCFlowSettings.load()
        let root = self.root
        flowStep = .turningOver
        renderFlow()
        statusLine.stringValue = "Looking at what to turn over\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            let (src, why) = TQCFlow.sources(root, scope: set.scope, list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] }, isDir: { p in
                var b: ObjCBool = false
                return fm.fileExists(atPath: p, isDirectory: &b) && b.boolValue
            })
            DispatchQueue.main.async {
                guard let s = self else { return }
                guard let sources = src else {
                    s.flowStep = .ready
                    s.renderFlow()
                    s.statusLine.stringValue = ""
                    s.inform("Nothing to turn over", why ?? "Nothing was copied.")
                    return
                }
                App.log.info("TQC-21 workflow: turnover started (\(d.elvis ? "Elvis zone" : "folder"), \(sources.count) item(s))")
                if d.elvis { s.flowRoute(set.elvisZone, sources, next: .askIngest, back: .ready, what: "Turnover") }
                else { s.flowCopy(sources, into: d.folder) }
            }
        }
    }

    /// Manual Transfer: PhotoLab's checked copy (temporary name, verified, never over a file: same names are kept
    /// both), with progress; Cancel stops it.
    fileprivate func flowCopy(_ sources: [String], into folder: String) {
        progressBar.isHidden = false
        progressBar.isIndeterminate = false
        progressBar.doubleValue = 0
        statusLine.stringValue = "Copying\u{2026}"
        flowCopyStop = PluginAtomicInt()
        let stop = flowCopyStop
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let kit = PluginKit.shared
            let sem = DispatchSemaphore(value: 0)
            var out: [String: Any] = [:]
            var failure: String?
            let id = kit.call("host.files.copy", ["sources": sources, "into": folder, "conflict": "keepBoth"], progress: { p in
                let b = (p["bytes"] as? NSNumber)?.doubleValue ?? 0, t = (p["total"] as? NSNumber)?.doubleValue ?? 0
                let n = (p["files"] as? NSNumber)?.intValue ?? 0, nt = (p["filesTotal"] as? NSNumber)?.intValue ?? 0
                DispatchQueue.main.async {
                    if t > 0 { self?.progressBar.doubleValue = min(1, b / t) }
                    self?.statusLine.stringValue = "Copying \(min(n + 1, max(nt, 1))) of \(max(nt, 1))\u{2026}"
                }
            }) { r in
                if let res = r.result { out = res } else { failure = r.message ?? "PhotoLab could not copy it." }
                sem.signal()
            }
            DispatchQueue.main.async { self?.flowCopyCall = id }
            var asked = false
            while sem.wait(timeout: .now() + 0.3) == .timedOut {
                if stop.value != 0 && !asked { asked = true; kit.cancel(id) }
            }
            let done = (out["done"] as? [Any] ?? []).count
            let failed = (out["failed"] as? [[String: Any]] ?? [])
            let cancelled = (out["cancelled"] as? Bool) ?? false
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.flowCopyCall = 0
                s.progressBar.isHidden = true
                PluginKit.shared.foldersChanged([folder])
                if stop.value != 0 { return }               // Cancel: the window is closing
                if let f = failure ?? (cancelled ? "The copy was stopped." : nil) ?? (failed.isEmpty ? nil :
                    "\(failed.count) item(s) were not copied:\n" + failed.prefix(6).map { "\(TQC.base(TQC.str($0["path"]))): \(TQC.str($0["why"]))" }.joined(separator: "\n")) {
                    App.log.warn("W-TQC-21 workflow: the turnover copy did not complete (\(done) done, \(failed.count) failed)")
                    s.statusLine.stringValue = "\(done) item(s) copied."
                    s.flowStep = .ready
                    s.renderFlow()
                    s.inform("Turnover not complete", f + "\n\nWhat was copied stays where it is; Turnover again keeps both copies of anything already there.")
                    return
                }
                App.log.info("TQC-22 workflow: turnover copy done (\(done) item(s))")
                s.statusLine.stringValue = "Turned over: \(done) item(s) copied."
                s.flowStep = .askIngest
                s.renderFlow()
            }
        }
    }

    /// Routes through a File Router zone (in this program: the File Router window shows it), then goes on to `next`,
    /// or back to `back` when it didn't all go.
    fileprivate func flowRoute(_ zone: String, _ paths: [String], options: [String: Any] = [:], next: FlowStep, back: FlowStep, what: String) {
        statusLine.stringValue = "File Router: \(zone)\u{2026}"
        if let problem = FRRoute.run(zone: zone, paths: paths, options: options, done: { [weak self] ok, text in
            guard let s = self else { return }
            s.window?.makeKeyAndOrderFront(nil)
            if ok {
                FRWindow.shared?.closeAfterRoute()      // alpha.148 (user): its drop is done - File Router's window goes
                App.log.info("TQC-23 workflow: \(what == "Turnover" ? "turnover" : "archive") routing done")
                s.statusLine.stringValue = "\(what): File Router finished."
                s.flowStep = next
                s.renderFlow()
            } else {
                App.log.warn("W-TQC-23 workflow: \(what == "Turnover" ? "turnover" : "archive") routing did not finish")
                s.statusLine.stringValue = "\(what): File Router did not finish."
                s.flowStep = back
                s.renderFlow()
                s.inform("\(what) did not finish", (text.isEmpty ? "File Router stopped." : text) + "\n\nNothing more is sent. Click \(what == "Turnover" ? "Turnover" : "Archive Job") to try again.")
            }
        }) {
            statusLine.stringValue = ""
            flowStep = back
            renderFlow()
            inform("File Router", problem)
        }
    }

    // MARK: Paperwork (the dashboards' values), read once in the background

    fileprivate func flowReadPaperwork(_ then: (() -> Void)?) {
        if let t = then { flowPaperworkWaiters.append(t) }
        if flowPaperwork != nil || flowPaperworkError != nil {
            let w = flowPaperworkWaiters
            flowPaperworkWaiters = []
            for f in w { f() }
            return
        }
        if flowPaperworkReading { return }
        flowPaperworkReading = true
        let path = root
        let conf = TQCSettings.load()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (j, err) = TQCPaperwork.analyze([path], conf: conf, readMeta: { file in
                let r = PluginKit.shared.callAndWait("host.exif.read", ["files": [file], "args": TQCPaperwork.readArgs], timeout: 60)
                return (r.result?["records"] as? [Any])?.first as? [String: Any]
            }, progress: { _ in })
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.flowPaperworkReading = false
                s.flowPaperwork = j
                s.flowPaperworkError = j == nil ? (err ?? "The job\u{2019}s paperwork could not be read.") : nil
                let w = s.flowPaperworkWaiters
                s.flowPaperworkWaiters = []
                for f in w { f() }
            }
        }
    }

    // MARK: Ingest Dashboard (Paperwork's Add to Dashboard)

    @objc fileprivate func flowIngestYes(_ sender: Any?) {
        guard flowStep == .askIngest || flowStep == .ingestDone else { return }
        statusLine.stringValue = "Reading the job\u{2019}s paperwork\u{2026}"
        flowReadPaperwork { [weak self] in
            guard let s = self else { return }
            guard let j = s.flowPaperwork else {
                s.statusLine.stringValue = ""
                s.inform("Ingest Dashboard", (s.flowPaperworkError ?? "") + "\n\nOpen Paperwork\u{2026} to see the values, or click No to skip the dashboard.")
                return
            }
            var v: [String: String] = [:]
            for (k, _) in TQCPaperwork.fields { v[k] = TQC.str(j[k]) }
            s.flowFillIngest(v, replace: false)
        }
    }

    fileprivate func flowFillIngest(_ v: [String: String], replace: Bool) {
        statusLine.stringValue = "Filling the dashboard\u{2019}s new-job dialog in Chrome\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = TQCDashboard.fill(v, replace: replace)
            DispatchQueue.main.async {
                guard let s = self else { return }
                let status = TQC.str(res["status"]), msg = TQC.str(res["message"])
                s.statusLine.stringValue = msg
                switch status {
                case "ok", "partial":
                    s.flowStep = .ingestDone
                    s.renderFlow()
                    if status == "partial" { s.inform("Ingest Dashboard", msg) }
                case "notempty":
                    let busy = (res["fields"] as? [String] ?? []).joined(separator: ", ")
                    if s.ask("The new-job dialog in Chrome already has something different in: \(busy).\n\nReplace it with this job\u{2019}s values?", "Replace") {
                        s.flowFillIngest(v, replace: true)
                    }
                case "jsoff":
                    let al = ThemedAlert()
                    al.messageText = "Turn on a Chrome setting"
                    al.informativeText = msg
                    al.addButton(withTitle: "OK")
                    al.addButton(withTitle: "Copy for Bookmark")
                    if al.runModal() != .alertFirstButtonReturn {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(TQCDashboard.bookmarkPacket(v), forType: .string)
                        s.statusLine.stringValue = "Copied for the bookmark: in Chrome click it and paste."
                        s.flowStep = .ingestDone
                        s.renderFlow()
                    }
                default:
                    s.inform("Ingest Dashboard", msg.isEmpty ? "The dashboard could not be filled." : msg)
                }
            }
        }
    }

    @objc fileprivate func flowIngestNo(_ sender: Any?) {
        guard flowStep == .askIngest else { return }
        flowStep = .askBasics
        renderFlow()
    }

    @objc fileprivate func flowIngestDone(_ sender: Any?) {
        guard flowStep == .ingestDone else { return }
        App.log.info("TQC-24 workflow: ingest dashboard done")
        flowStep = .askBasics
        renderFlow()
    }

    // MARK: Basics Dashboard (Shots in the Can, Photo Packages)

    @objc fileprivate func flowBasicsBoth(_ sender: Any?) { flowBasics(package: true) }
    @objc fileprivate func flowBasicsShots(_ sender: Any?) { flowBasics(package: false) }

    @objc fileprivate func flowBasicsAgain(_ sender: Any?) {
        guard flowStep == .basicsDone else { return }
        flowStep = .askBasics
        flowBasics(package: flowBasicsPackage)
    }

    fileprivate func flowBasics(package: Bool) {
        guard flowStep == .askBasics, !flowBasicsBusy else { return }
        flowBasicsPackage = package
        statusLine.stringValue = "Reading the job\u{2019}s paperwork\u{2026}"
        flowReadPaperwork { [weak self] in
            guard let s = self else { return }
            let set = TQCFlowSettings.load()
            let name = TQCFlow.jobName(s.flowPaperwork, root: s.root), pts = TQCFlow.points(s.flowPaperwork)
            let link = TQCFlow.basicsLink(set.basicsAddress, name: name, points: pts, package: package)
            let base = TQCFlow.basicsBase(set.basicsAddress)
            let js = TQCFlow.basicsFillJS(name: name, points: pts, package: package)
            s.statusLine.stringValue = "Opening the Basics Dashboard in Chrome and filling it in\u{2026}"
            s.flowBasicsBusy = true             // the question's buttons do nothing while Chrome works
            DispatchQueue.global(qos: .userInitiated).async {
                let st = TQCFlowChrome.show(link: link, base: base, js: js)
                DispatchQueue.main.async {
                    App.log.info("TQC-25 workflow: basics dashboard (\(package ? "shots and package" : "shots")): \(st)")
                    s.flowBasicsStatus = st
                    s.flowBasicsBusy = false
                    s.statusLine.stringValue = s.flowPaperwork == nil ? "The paperwork could not be read: the job folder\u{2019}s name and 0 points were used." :
                        "Values: \(name), \(pts) point\(pts == 1 ? "" : "s")" + (package ? ", and the Photo Package." : ".")
                    s.flowStep = .basicsDone
                    s.renderFlow()
                }
            }
        }
    }

    @objc fileprivate func flowBasicsNo(_ sender: Any?) {
        guard flowStep == .askBasics, !flowBasicsBusy else { return }
        flowStep = .archiveReady
        renderFlow()
    }

    @objc fileprivate func flowBasicsDone(_ sender: Any?) {
        guard flowStep == .basicsDone else { return }
        flowStep = .archiveReady
        renderFlow()
    }

    // MARK: Archive Job: Prepare for Archive, then File Router's Archive zone

    /// alpha.161 (user): Archive Job first shows where the job goes (Confirm Destination: Yes / No - No: choose it).
    @objc fileprivate func flowArchive(_ sender: Any?) {
        guard flowStep == .archiveReady, !busy, !scanning else { return }
        flowDestText = ""
        flowDestBusy = false
        flowArchiveFolder = nil
        flowStep = .confirmArchive
        renderFlow()
        let zoneName = TQCFlowSettings.load().archiveZone
        flowWorkOutDestination(zoneName, paths: [root], subs: []) { [weak self] found, shortcut, lines, start in
            guard let s = self, s.flowStep == .confirmArchive else { return }
            guard found else {
                s.flowStep = .archiveReady
                s.renderFlow()
                s.inform("File Router", "File Router on this Mac has no drop zone called \u{201C}\(zoneName)\u{201D}. Set the archive zone\u{2019}s name in Turnover\u{2019}s Settings. Nothing was changed.")
                return
            }
            // alpha.162 (user): the archive goes to Elvis - a folder route is not offered for it
            if shortcut {
                s.flowStep = .archiveReady
                s.renderFlow()
                s.inform("Archive Job", "Turnover\u{2019}s archive zone \u{201C}\(zoneName)\u{201D} copies into a folder, but the archive goes to Elvis. Choose File Router\u{2019}s Elvis archive route as the archive zone in Turnover\u{2019}s Settings. Nothing was changed.")
                return
            }
            s.flowDestShortcut = false
            s.flowDestStart = start
            s.flowDestText = lines.joined(separator: "\n")
            App.log.info("TQC-34 workflow: archive destination previewed")
            s.renderFlow()
        }
    }

    @objc fileprivate func flowArchiveYes(_ sender: Any?) {
        guard flowStep == .confirmArchive, !flowDestBusy else { return }
        flowArchiveGo()
    }

    @objc fileprivate func flowArchiveNo(_ sender: Any?) {
        guard flowStep == .confirmArchive, !flowDestBusy else { return }
        flowChooseDestination(shortcut: false, start: flowDestStart, what: "Choose the Archive Folder in Elvis") { [weak self] folder in
            guard let s = self, s.flowStep == .confirmArchive, let f = folder else { return }
            App.log.info("TQC-35 workflow: archive folder chosen by hand")
            s.flowArchiveFolder = f
            s.flowArchiveGo()
        }
    }

    fileprivate func flowArchiveGo() {
        guard flowStep == .confirmArchive, !busy, !scanning else { return }
        flowStep = .archiving
        renderFlow()
        if prepared { flowArchiveRoute(); return }      // already prepared (and not rescanned since)
        guard let r = result, r.openIssues.isEmpty else {
            flowStep = .archiveReady
            renderFlow()
            inform("Archive Job", "The job has open items again (see the list). Fix or confirm them, then click Archive Job. Nothing was changed.")
            return
        }
        prepareForArchive(nil)
    }

    /// Prepare for Archive has finished (or stopped): on to the archive zone.
    fileprivate func flowPrepared(cancelled: Bool, problems: Int) {
        guard flowStep == .archiving else { return }
        if cancelled { flowStep = .archiveReady; renderFlow(); return }
        if problems > 0 && !ask("Prepare for Archive finished with \(problems) problem(s) (listed on the right).\n\nCopy the job to the archive anyway?", "Copy to Archive") {
            flowStep = .archiveReady
            renderFlow()
            return
        }
        flowArchiveRoute()
    }

    fileprivate func flowArchiveRoute() {
        let set = TQCFlowSettings.load()
        renderFlow()
        flowRoute(set.archiveZone, [root], options: flowArchiveFolder.map { ["folder": $0, "selects_name": TQCConfig.selectsFolder, "no_replace": true] as [String: Any] }
                    ?? ["selects_name": TQCConfig.selectsFolder, "no_replace": true], next: .archivedDone, back: .archiveReady, what: "Archive")
    }

    /// Done: the job folder in its original place gets "_LTO" at the end of its name.
    @objc fileprivate func flowArchivedDone(_ sender: Any?) {
        guard flowStep == .archivedDone else { return }
        let old = root, name = Paths.lastComponent(root), new = TQCFlow.ltoName(name)
        if new == name { flowStep = .printReady; renderFlow(); return }
        statusLine.stringValue = "Renaming the job folder\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.files.rename", ["path": old, "name": new], timeout: 120)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let np = r.result?["path"] as? String {
                    App.log.info("TQC-26 workflow: job folder marked _LTO")
                    s.jobMoved(to: np)
                    PluginKit.shared.foldersChanged([Paths.parent(np)])
                    s.statusLine.stringValue = "Renamed \u{201C}\(new)\u{201D}."
                    s.flowStep = .printReady
                    s.renderFlow()
                } else {
                    App.log.warn("W-TQC-26 workflow: the job folder could not be renamed")
                    s.statusLine.stringValue = ""
                    s.inform("Not renamed", (r.message ?? "PhotoLab could not rename the job folder.") + "\n\nThe job is archived; only its name was not changed. Click Done to try again.")
                }
            }
        }
    }

    // MARK: Print Paperwork (alpha.152, user): Paperwork's PDF into Downloads, opened in Preview with its Print dialog

    @objc fileprivate func flowPrintSkip(_ sender: Any?) {
        guard flowStep == .printReady else { return }
        flowStep = .finished
        renderFlow()
    }

    @objc fileprivate func flowPrint(_ sender: Any?) {
        guard flowStep == .printReady else { return }
        flowStep = .printing
        renderFlow()
        statusLine.stringValue = "Reading the job\u{2019}s paperwork\u{2026}"
        flowReadPaperwork { [weak self] in
            guard let s = self else { return }
            guard let j = s.flowPaperwork else {
                s.flowStep = .printReady
                s.renderFlow()
                s.statusLine.stringValue = ""
                s.inform("Paperwork", (s.flowPaperworkError ?? "The job\u{2019}s paperwork could not be read.") + "\n\nClick Skip, or Print Paperwork to try again.")
                return
            }
            s.statusLine.stringValue = "Making the paperwork PDF\u{2026}"
            let folder = TQCPaperwork.templatesDir, outDir = TQCPaperwork.outputDir
            DispatchQueue.global(qos: .userInitiated).async {
                var notes: [String] = []
                let (data, name, err) = TQCPDFFill.generate(j, folder: folder, notes: &notes)
                var path: String? = nil, failure = err
                if let d = data {
                    // never over another file: an earlier PDF of that name stays, the new one gets a free name
                    let r = PluginKit.shared.callAndWait("host.files.writeNew", ["folder": outDir, "name": name, "data": d.base64EncodedString(), "replace": false], timeout: 120)
                    path = r.result?["path"] as? String
                    if path == nil { failure = "PhotoLab could not save the PDF: \(r.message ?? "unknown problem"). Nothing was changed." }
                }
                var printed = false
                if let p = path { printed = TQCFlowPrint.openAndPrint(p) }
                DispatchQueue.main.async {
                    guard let p = path else {
                        App.log.warn("W-TQC-30 workflow: the paperwork PDF was not made")
                        s.flowStep = .printReady
                        s.renderFlow()
                        s.statusLine.stringValue = ""
                        s.inform("Paperwork not made", (failure ?? "The PDF could not be made.") + "\n\nClick Print Paperwork to try again, or Skip.")
                        return
                    }
                    PluginKit.shared.foldersChanged([outDir])
                    App.log.info("TQC-30 workflow: paperwork PDF saved, \(printed ? "Print dialog shown" : "opened without the Print dialog")")
                    s.flowPrintedName = "\u{201C}" + TQC.base(p) + "\u{201D} in " + TQC.base(TQC.dir(p))
                    s.statusLine.stringValue = printed ? "The paperwork is open in Preview with its Print dialog: press Return to print." :
                        "The paperwork is open: choose File > Print (Command-P) to print it."
                    if !notes.isEmpty { s.inform("Paperwork", "Saved, but check this: " + notes.joined(separator: " ")) }
                    s.flowStep = .finished
                    s.renderFlow()
                }
            }
        }
    }

    // MARK: Cancel, close, settings, File Router

    /// Stops a running copy or routing (the window is closing).
    fileprivate func flowStopRunning() {
        flowCopyStop.value = 1
        if flowCopyCall != 0 { PluginKit.shared.cancel(flowCopyCall) }
        if FRRoute.busy && (flowStep == .turningOver || flowStep == .archiving) { FRRoute.cancel() }
    }

    @objc fileprivate func flowCancelPressed(_ sender: Any?) {
        if flowStep == .finished { window?.close(); return }
        guard flowConfirmLeave() else { return }
        flowLeaving = true
        window?.close()
    }

    /// Cancel (and the close button during the workflow): asks, then stops what is running.
    fileprivate func flowConfirmLeave() -> Bool {
        let running = flowStep == .turningOver || flowStep == .archiving || busy
        let text = running ? "Stop what is running and leave the workflow for this job? What is already copied, uploaded or prepared stays as it is."
                           : "Leave the workflow for this job? What is already done stays done."
        let a = ThemedAlert()
        a.messageText = "Leave the Turnover?"
        a.informativeText = text
        a.addButton(withTitle: "Leave")
        a.addButton(withTitle: "Keep Going")
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        App.log.info("TQC-27 workflow: cancelled at a step")
        if busy { stopFlag.value = 1 }
        flowStopRunning()
        return true
    }

    @objc fileprivate func flowClose(_ sender: Any?) { window?.close() }

    @objc fileprivate func openFileRouter(_ sender: Any?) { FRWindow.show() }

    /// Turnover's settings: what is turned over, File Router's zones, the Basics Dashboard's address.
    @objc fileprivate func flowSettings(_ sender: Any?) {
        var set = TQCFlowSettings.load()
        let zones = FRRoute.zoneNames(FRWindow.shared?.engine.settings ?? FRConfig.load())
        let a = ThemedAlert()
        a.messageText = "Turnover Settings"
        a.informativeText = "File Router zones on this Mac: " + (zones.isEmpty ? "none yet" : zones.joined(separator: ", "))
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 150))
        func lab(_ t: String, _ y: CGFloat) {
            let l = NSTextField(labelWithString: t)
            l.frame = NSRect(x: 0, y: y + 3, width: 170, height: 18)
            v.addSubview(l)
        }
        lab("Manual Transfer copies:", 118)
        let scope = NSPopUpButton(frame: NSRect(x: 172, y: 114, width: 288, height: 26))
        scope.addItems(withTitles: TQCTransferScope.all.map { $0.label })
        scope.selectItem(at: TQCTransferScope.all.firstIndex(of: set.scope) ?? 0)
        v.addSubview(scope)
        lab("Elvis zone (File Router):", 82)
        let elvis = NSComboBox(frame: NSRect(x: 172, y: 80, width: 288, height: 24))
        elvis.addItems(withObjectValues: zones)
        elvis.stringValue = set.elvisZone
        v.addSubview(elvis)
        lab("Archive zone (File Router):", 46)
        let arch = NSComboBox(frame: NSRect(x: 172, y: 44, width: 288, height: 24))
        arch.addItems(withObjectValues: zones)
        arch.stringValue = set.archiveZone
        v.addSubview(arch)
        lab("Basics Dashboard address:", 10)
        let addr = NSTextField(string: set.basicsAddress)
        addr.frame = NSRect(x: 172, y: 8, width: 288, height: 24)
        v.addSubview(addr)
        a.accessoryView = v
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        set.scope = TQCTransferScope.all[max(0, scope.indexOfSelectedItem)]
        if !TQC.strip(elvis.stringValue).isEmpty { set.elvisZone = TQC.strip(elvis.stringValue) }
        if !TQC.strip(arch.stringValue).isEmpty { set.archiveZone = TQC.strip(arch.stringValue) }
        if let a = TQCFlow.normalizedAddress(addr.stringValue) { set.basicsAddress = a }
        else if !TQC.strip(addr.stringValue).isEmpty { inform("Not an address", "That doesn\u{2019}t look like a web address (for example http://127.0.0.1:8770). The Basics Dashboard\u{2019}s address was not changed.") }
        set.save()
        App.log.info("TQC-28 workflow settings saved")
        renderFlow()
    }
}

/// alpha.152: opens a PDF in Preview and brings up Preview's Print dialog (AppleScript); if Preview can't be told,
/// the PDF is just opened.
enum TQCFlowPrint {
    static let script = """
    on run argv
        set f to POSIX file (item 1 of argv)
        tell application "Preview"
            activate
            open f
            delay 1.5
            ignoring application responses
                print front document with print dialog
            end ignoring
        end tell
        return "OK"
    end run
    """

    static func openAndPrint(_ path: String) -> Bool {
        var args: [String] = []
        for line in script.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty { args += ["-e", line] }
        args.append(path)
        let p = Process()
        p.launchPath = "/usr/bin/osascript"
        p.arguments = args
        let outP = Pipe(), errP = Pipe()
        p.standardOutput = outP; p.standardError = errP
        var out = Data()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { out = outP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { _ = errP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        p.launch()
        if g.wait(timeout: .now() + 60) == .timedOut { p.terminate() }
        p.waitUntilExit()
        if p.terminationStatus == 0, (String(data: out, encoding: .utf8) ?? "").contains("OK") { return true }
        App.log.warn("W-TQC-31 Preview could not be told to print (osascript status \(p.terminationStatus)); the PDF was opened")
        DispatchQueue.main.async { _ = NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        return false
    }
}

/// alpha.148: the darkening layer of the workflow's take-over: it takes every click, scroll, key and drop that is
/// not meant for the dialog on it.
final class TQCFlowShade: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        registerForDraggedTypes([NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType"), NSPasteboard.PasteboardType(rawValue: "public.file-url")])
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var acceptsFirstResponder: Bool { return true }
    override var isOpaque: Bool { return false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func keyDown(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { return nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { return [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { return false }
}

/// Shows the Basics Dashboard in Chrome (TQCFlow.chromeScript); without Chrome, the default browser.
enum TQCFlowChrome {
    /// Answers filled | norole | nofields | jsoff | error | nochrome (TQCFlow.basicsMessage says each).
    static func show(link: String, base: String, js: String) -> String {
        // alpha.148: the script goes in as -e lines (not on standard input), then its three arguments
        var args: [String] = []
        for line in TQCFlow.chromeScript.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            args += ["-e", line]
        }
        args += [link, base, js]
        let p = Process()
        p.launchPath = "/usr/bin/osascript"
        p.arguments = args
        let outP = Pipe(), errP = Pipe()
        p.standardOutput = outP; p.standardError = errP
        var out = Data(), err = Data()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { out = outP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { err = errP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        p.launch()
        if g.wait(timeout: .now() + 90) == .timedOut { p.terminate() }
        p.waitUntilExit()
        let answer = (String(data: out, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if p.terminationStatus == 0, answer.hasPrefix("OK") {
            let st = answer.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if st.hasPrefix("js") {
                App.log.warn("W-TQC-29 Chrome would not run the Basics Dashboard fill (AppleScript error \(st.dropFirst(2)))")
                return "jsoff"
            }
            let known = ["filled", "norole", "nofields", "error"]
            App.log.info("TQC-29 Basics Dashboard page: \(known.contains(st) ? st : "unknown answer")")
            return known.contains(st) ? st : "error"
        }
        // the log gets only AppleScript's error number (e.g. -1743: not allowed to control Chrome), no text
        let e = String(data: err, encoding: .utf8) ?? ""
        var code = "none"
        if let r = e.range(of: "\\(-?[0-9]+\\)\\s*$", options: .regularExpression) {
            code = String(e[r]).trimmingCharacters(in: CharacterSet(charactersIn: "() \n"))
        }
        App.log.warn("W-TQC-25 Chrome could not be told to show the Basics Dashboard (osascript status \(p.terminationStatus), error \(code)); opened with the default browser")
        if let u = URL(string: link) { DispatchQueue.main.async { _ = NSWorkspace.shared.open(u) } }
        return "nochrome"
    }
}

/// A flipped document view (the detail starts at the top).
private final class TQCFlippedView: NSView {
    override var isFlipped: Bool { return true }
}

/// alpha.158: Route to Elvis's list of 02 Selects' parts, top down.
final class TQCFlippedStack: NSStackView {
    override var isFlipped: Bool { return true }
}
