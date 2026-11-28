// IngestWindow.swift  (PhotoLab, after PhotoLab 1's ingest_dialog.py and Photo Mechanic's Ingest)
// File > Ingest... (Cmd-G): a memory card (or any folder) copied into the lab - destination folder and
// new names from variables, the metadata template written to the copies, an optional backup copy,
// shots already ingested skipped, the card ejected at the end. The work is IngestEngine (Core).

import AppKit

final class IngestWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSMenuDelegate {
    static var shared: IngestWindow?

    private let sourcePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let destField = NSTextField(string: "")
    private let secondCheck = NSButton(checkboxWithTitle: "Also copy to:", target: nil, action: nil)
    private let secondField = NSTextField(string: "")
    private let folderCheck = NSButton(checkboxWithTitle: "Into a folder named:", target: nil, action: nil)
    private let folderField = NSTextField(string: "")
    private let runSeqField = NSTextField(string: "001")
    private let renameCheck = NSButton(checkboxWithTitle: "Rename the files:", target: nil, action: nil)
    private let renameField = NSTextField(string: "")
    private let shotSeqField = NSTextField(string: "0001")
    private let metaPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let skipCheck = NSButton(checkboxWithTitle: "Skip shots ingested before (from this card)", target: nil, action: nil)
    private let picturesCheck = NSButton(checkboxWithTitle: "Pictures only (with their sidecars and sound notes)", target: nil, action: nil)
    private let ejectCheck = NSButton(checkboxWithTitle: "Eject the card when everything was copied", target: nil, action: nil)
    private let summary = NSTextField(labelWithString: "")
    private let example = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let logView = NSTextView()
    private var ingestButton: NSButton!
    private var openButton: NSButton!
    private var sources: [String] = []
    private var source = ""
    private var shots: [IngestShot] = []
    private var exampleRec: [String: Any] = [:]
    private var engine: IngestEngine?
    private var lastFolder = ""
    private var scanGen = 0

    static func show() {
        let w = shared ?? IngestWindow()
        shared = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.refreshSources()
    }

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 700),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Ingest"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 680, height: 560)
        super.init(window: w)
        w.delegate = self
        build()
        load()
        if !w.setFrameUsingName("PhotoLabIngest") { w.center() }
        w.setFrameAutosaveName("PhotoLabIngest")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Building

    private func label(_ s: String, _ w: CGFloat = 130) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: w).isActive = true
        return l
    }

    private func row(_ v: [NSView]) -> NSStackView {
        let s = NSStackView(views: v)
        s.orientation = .horizontal
        s.alignment = .firstBaseline
        s.spacing = 8
        return s
    }

    private func wide(_ f: NSTextField, _ w: CGFloat = 360) {
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: w).isActive = true
        f.delegate = self
    }

    private func choose(_ title: String, _ sel: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: sel)
        b.bezelStyle = .rounded
        return b
    }

    private func build() {
        guard let content = window?.contentView else { return }
        sourcePopup.target = self
        sourcePopup.action = #selector(sourceChosen(_:))
        for f in [destField, secondField, folderField, renameField] { wide(f) }
        for f in [runSeqField, shotSeqField] { wide(f, 60) }
        destField.placeholderString = "/Volumes/Share/Jobs"
        secondField.placeholderString = "a backup place (another disk)"
        folderField.placeholderString = "{datesort}_{suppcat1}"
        renameField.placeholderString = "{datesort}_{seqn}"
        runSeqField.toolTip = "{seqn} in the folder name: this run's number (one per ingest), one more next time. Its digits: 001 gives 001."
        shotSeqField.toolTip = "{seqn} in the file names: the first shot's number, then one more per shot (RAW and JPEG of one shot share it)."
        folderField.toolTip = "Variables are worked out from each shot (and from the metadata template's values: {suppcat1} is the template's when it has one). \"/\" makes sub-folders."
        renameField.toolTip = "The new name without extension (each file keeps its own). Empty: the names stay. \"/\" makes sub-folders."
        for c in [secondCheck, folderCheck, renameCheck, skipCheck, picturesCheck, ejectCheck] {
            c.target = self
            c.action = #selector(changed(_:))
        }
        metaPopup.target = self
        metaPopup.action = #selector(changed(_:))
        metaPopup.menu?.delegate = self
        summary.textColor = NSColor.secondaryLabelColor
        example.textColor = NSColor.secondaryLabelColor
        example.lineBreakMode = .byTruncatingMiddle
        example.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let rows: [NSView] = [
            row([label("Copy from:"), sourcePopup, choose("Choose Folder\u{2026}", #selector(chooseSource(_:)))]),
            row([label(""), summary]),
            row([label("Copy to:"), destField, choose("Choose\u{2026}", #selector(chooseDest(_:)))]),
            row([label(""), secondCheck, secondField, choose("Choose\u{2026}", #selector(chooseSecond(_:)))]),
            row([label(""), folderCheck, folderField, VariablesMenu.button()]),
            row([label(""), NSTextField(labelWithString: "{seqn} in the folder name (this run's number):"), runSeqField]),
            row([label(""), renameCheck, renameField, VariablesMenu.button()]),
            row([label(""), NSTextField(labelWithString: "{seqn} in the file names starts at:"), shotSeqField]),
            row([label("Metadata:"), metaPopup]),
            row([label(""), skipCheck]),
            row([label(""), picturesCheck]),
            row([label(""), ejectCheck]),
            row([label("Example:"), example]),
        ]
        let form = NSStackView(views: rows)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8

        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        logView.isEditable = false
        logView.font = NSFont.userFixedPitchFont(ofSize: 10) ?? NSFont.systemFont(ofSize: 10)
        logView.textContainerInset = NSSize(width: 4, height: 4)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = logView
        logView.autoresizingMask = [.width]
        logView.isVerticallyResizable = true

        ingestButton = NSButton(title: "Ingest", target: self, action: #selector(ingest(_:)))
        ingestButton.bezelStyle = .rounded
        ingestButton.keyEquivalent = "\r"
        openButton = NSButton(title: "Open the Folder", target: self, action: #selector(openFolder(_:)))
        openButton.bezelStyle = .rounded
        openButton.isEnabled = false
        let close = NSButton(title: "Close", target: self, action: #selector(closeOrStop(_:)))
        close.bezelStyle = .rounded
        close.keyEquivalent = "\u{1b}"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [openButton, spacer, close, ingestButton])
        buttons.orientation = .horizontal

        for v in [form, bar, scroll, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            form.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -14),
            bar.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 12),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
    }

    // MARK: Settings kept

    private let d = UserDefaults.standard

    private func load() {
        destField.stringValue = d.string(forKey: "ingest.dest") ?? ""
        secondField.stringValue = d.string(forKey: "ingest.second") ?? ""
        secondCheck.state = d.bool(forKey: "ingest.secondOn") ? .on : .off
        folderField.stringValue = d.string(forKey: "ingest.folder") ?? "{datesort}"
        folderCheck.state = (d.object(forKey: "ingest.folderOn") as? Bool ?? true) ? .on : .off
        runSeqField.stringValue = d.string(forKey: "ingest.runSeq") ?? "001"
        renameField.stringValue = d.string(forKey: "ingest.rename") ?? "{datesort}_{seqn}"
        renameCheck.state = d.bool(forKey: "ingest.renameOn") ? .on : .off
        shotSeqField.stringValue = d.string(forKey: "ingest.shotSeq") ?? "0001"
        skipCheck.state = (d.object(forKey: "ingest.skip") as? Bool ?? true) ? .on : .off
        picturesCheck.state = d.bool(forKey: "ingest.pictures") ? .on : .off
        ejectCheck.state = d.bool(forKey: "ingest.eject") ? .on : .off
        rebuildMetaMenu()
    }

    private func save() {
        d.set(destField.stringValue, forKey: "ingest.dest")
        d.set(secondField.stringValue, forKey: "ingest.second")
        d.set(secondCheck.state == .on, forKey: "ingest.secondOn")
        d.set(folderField.stringValue, forKey: "ingest.folder")
        d.set(folderCheck.state == .on, forKey: "ingest.folderOn")
        d.set(runSeqField.stringValue, forKey: "ingest.runSeq")
        d.set(renameField.stringValue, forKey: "ingest.rename")
        d.set(renameCheck.state == .on, forKey: "ingest.renameOn")
        d.set(shotSeqField.stringValue, forKey: "ingest.shotSeq")
        d.set(skipCheck.state == .on, forKey: "ingest.skip")
        d.set(picturesCheck.state == .on, forKey: "ingest.pictures")
        d.set(ejectCheck.state == .on, forKey: "ingest.eject")
        d.set(metaPopup.indexOfSelectedItem <= 0 ? "" : (metaPopup.titleOfSelectedItem ?? ""), forKey: "ingest.meta")
    }

    private func rebuildMetaMenu() {
        let keep = metaPopup.numberOfItems > 0 ? (metaPopup.titleOfSelectedItem ?? "") : (d.string(forKey: "ingest.meta") ?? "")
        metaPopup.removeAllItems()
        metaPopup.addItem(withTitle: "None (the files as they are)")
        metaPopup.addItem(withTitle: "Metadata Template (Cmd-I)")
        for n in TemplateSnapshot.presetNames { metaPopup.addItem(withTitle: n) }
        if !keep.isEmpty, metaPopup.indexOfItem(withTitle: keep) >= 0 { metaPopup.selectItem(withTitle: keep) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === metaPopup.menu { rebuildMetaMenu() }
    }

    private var templateSnapshot: TemplateSnapshot? {
        let i = metaPopup.indexOfSelectedItem
        if i <= 0 { return nil }
        return TemplateSnapshot.load(preset: i == 1 ? nil : metaPopup.titleOfSelectedItem)
    }

    // MARK: Source

    /// Cards: mounted volumes with a DCIM folder (or a video camera's PRIVATE/M4ROOT, AVCHD).
    static func cards() -> [String] {
        let fm = FileManager.default
        let vols = (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? []
        var out: [String] = []
        for v in vols.sorted() where !v.hasPrefix(".") {
            let root = Paths.join("/Volumes", v)
            // Network volumes are never cards (and reading them here could hang).
            if IOLog.isNetworkPath(root) { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: Paths.join(root, "DCIM"), isDirectory: &isDir), isDir.boolValue { out.append(root); continue }
            if fm.fileExists(atPath: Paths.join(root, "PRIVATE/M4ROOT")) || fm.fileExists(atPath: Paths.join(root, "PRIVATE/AVCHD")) { out.append(root) }
        }
        return out
    }

    private func refreshSources() {
        let was = source
        sources = IngestWindow.cards()
        sourcePopup.removeAllItems()
        for c in sources { sourcePopup.addItem(withTitle: "Card: " + Paths.lastComponent(c)) }
        if sources.isEmpty { sourcePopup.addItem(withTitle: "(no card - choose a folder)") }
        if !was.isEmpty && !sources.contains(where: { was.hasPrefix($0) }) {
            sourcePopup.addItem(withTitle: "Folder: " + Paths.lastComponent(was))
            sourcePopup.selectItem(at: sourcePopup.numberOfItems - 1)
        } else if let i = sources.firstIndex(where: { was.hasPrefix($0) }) {
            sourcePopup.selectItem(at: i)
        } else if !sources.isEmpty {
            setSource(IngestWindow.dcim(sources[0]))
            return
        }
        if was.isEmpty { summary.stringValue = "Insert a card, or choose the folder to copy from." }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if engine == nil { refreshSources() }
    }

    static func dcim(_ card: String) -> String {
        let p = Paths.join(card, "DCIM")
        return FileManager.default.fileExists(atPath: p) ? p : card
    }

    @objc private func sourceChosen(_ sender: Any?) {
        let i = sourcePopup.indexOfSelectedItem
        if i >= 0 && i < sources.count { setSource(IngestWindow.dcim(sources[i])) }
    }

    @objc private func chooseSource(_ sender: Any?) {
        if let p = pickFolder("Choose the folder (or card) to copy from") { setSource(p); refreshSources() }
    }

    @objc private func chooseDest(_ sender: Any?) {
        if let p = pickFolder("Choose where the pictures go") { destField.stringValue = p; changed(nil) }
    }

    @objc private func chooseSecond(_ sender: Any?) {
        if let p = pickFolder("Choose where the backup copy goes") { secondField.stringValue = p; secondCheck.state = .on; changed(nil) }
    }

    private func pickFolder(_ msg: String) -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.allowsMultipleSelection = false
        p.message = msg
        return p.runModal() == .OK ? p.url?.path : nil
    }

    private func setSource(_ p: String) {
        source = p
        shots = []
        exampleRec = [:]
        scanGen += 1
        let g = scanGen
        let only = picturesCheck.state == .on
        summary.stringValue = "Looking at \(Paths.lastComponent(p))\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let files = IngestEngine.scan(p)
            let sh = IngestPlan.shots(files, onlyPictures: only)
            let journal = IngestJournal(files: App.files)
            let card = IngestWindow.cardID(p)
            let before = sh.filter { s in s.files.allSatisfyCompat { journal.isDone(card, $0) } }.count
            DispatchQueue.main.async {
                guard let s = self, s.scanGen == g else { return }
                s.shots = sh
                let bytes = sh.reduce(Int64(0)) { $0 + $1.bytes }
                s.summary.stringValue = "\(sh.count) shot\(sh.count == 1 ? "" : "s"), \(FileOperations.sizeWords(bytes))"
                    + (before > 0 ? " - \(before) ingested before" : "")
                s.readExample()
            }
        }
    }

    /// The card's identity for "ingested before": its volume UUID (else its name).
    static func cardID(_ path: String) -> String {
        let u = URL(fileURLWithPath: path)
        let v = try? u.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return v?.volumeUUIDString ?? v?.volumeName ?? Paths.parent(path)
    }

    // MARK: Example

    private var texts: [String] {
        var t = [folderField.stringValue, renameField.stringValue]
        if let s = templateSnapshot { t += s.texts }
        return t
    }

    private func readExample() {
        guard let first = shots.first else { updateExample(); return }
        let p = first.primary.path
        let tx = texts
        let g = scanGen
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = TemplateReads.records([p], texts: tx)[p] ?? [:]
            DispatchQueue.main.async {
                guard let s = self, s.scanGen == g else { return }
                s.exampleRec = r
                s.updateExample()
            }
        }
    }

    private var settings: IngestSettings {
        var s = IngestSettings()
        s.source = source
        s.destination = destField.stringValue.trimmingCharacters(in: .whitespaces)
        s.secondDestination = secondCheck.state == .on ? secondField.stringValue.trimmingCharacters(in: .whitespaces) : ""
        s.folderTemplate = folderCheck.state == .on ? folderField.stringValue : ""
        s.runSeqText = runSeqField.stringValue
        s.renameTemplate = renameCheck.state == .on ? renameField.stringValue : ""
        s.shotSeqText = shotSeqField.stringValue
        if let t = templateSnapshot {
            s.template = IngestSettings.TemplateValues(values: t.values, ticked: t.ticked, modes: t.modes, rating: t.rating)
        }
        s.skipIngested = skipCheck.state == .on
        s.onlyPictures = picturesCheck.state == .on
        s.eject = ejectCheck.state == .on
        return s
    }

    private func updateExample() {
        guard let first = shots.first else { example.stringValue = ""; return }
        let s = settings
        let typed = s.template.map { $0.values.filter { !$0.value.isEmpty } } ?? [:]
        let run = IngestPlan.seq(s.runSeqText), shot = IngestPlan.seq(s.shotSeqText)
        let t = IngestPlan.target(first, settings: s, rec: exampleRec, typed: typed, runSeq: run.value, runWidth: run.width,
                                  shotSeq: shot.value, shotWidth: shot.width, now: Date())
        let dest = s.destination.isEmpty ? "(destination)" : s.destination
        let dir = t.dirParts.reduce(dest) { Paths.join($0, $1) }
        example.stringValue = Paths.join(dir, t.stem + (first.primary.ext.isEmpty ? "" : "." + first.primary.ext))
    }

    @objc private func changed(_ sender: Any?) {
        save()
        if sender as AnyObject? === picturesCheck, !source.isEmpty { setSource(source); return }
        updateExample()
    }

    func controlTextDidChange(_ obj: Notification) { changed(nil) }

    // MARK: Ingest

    private func say(_ line: String) {
        let at = logView.string.isEmpty ? "" : "\n"
        logView.textStorage?.append(NSAttributedString(string: at + line, attributes: [.font: logView.font ?? NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.textColor]))
        logView.scrollToEndOfDocument(nil)
        App.log.info("INGEST " + line)
    }

    @objc private func ingest(_ sender: Any?) {
        let s = settings
        guard !s.source.isEmpty, !shots.isEmpty else { say("Nothing to copy: choose a card or a folder with pictures."); return }
        var isDir: ObjCBool = false
        guard !s.destination.isEmpty, FileManager.default.fileExists(atPath: s.destination, isDirectory: &isDir), isDir.boolValue else {
            say("Choose where the pictures go (an existing folder).")
            return
        }
        if !s.secondDestination.isEmpty && !(FileManager.default.fileExists(atPath: s.secondDestination, isDirectory: &isDir) && isDir.boolValue) {
            say("The backup place is not an existing folder.")
            return
        }
        for dst in [s.destination, s.secondDestination] where !dst.isEmpty {
            if (dst + "/").hasPrefix(s.source + "/") { say("The destination is inside the source: choose another."); return }
        }
        save()
        let card = IngestWindow.cardID(s.source)
        let e = IngestEngine(settings: s, ops: App.ops, journal: IngestJournal(files: App.files))
        engine = e
        ingestButton.isEnabled = false
        openButton.isEnabled = false
        bar.doubleValue = 0
        let shotsNow = shots
        let tx = texts
        say("Ingest of \(shotsNow.count) shot(s) from \(Paths.lastComponent(s.source)) to \(s.destination)" + (s.secondDestination.isEmpty ? "" : " and \(s.secondDestination)"))
        e.onLog = { [weak self] l in DispatchQueue.main.async { self?.say(l) } }
        e.onProgress = { [weak self] done, total, bd, bt, cur in
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.bar.doubleValue = bt > 0 ? Double(bd) / Double(bt) : (total > 0 ? Double(done) / Double(total) : 1)
                s.summary.stringValue = cur.isEmpty ? "" : "\(min(done + 1, total)) of \(total): \(cur)"
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            e.onLog?("Reading the shots' details for the names and the metadata\u{2026}")
            let recs = TemplateReads.records(shotsNow.map { $0.primary.path }.filter { PhotoFormats.isImage(Paths.lastComponent($0)) }, texts: tx)
            let r = e.run(shots: shotsNow, cardID: card, records: recs)
            DispatchQueue.main.async { self?.finished(r, settings: s) }
        }
    }

    private func finished(_ r: IngestEngine.Result, settings s: IngestSettings) {
        engine = nil
        ingestButton.isEnabled = true
        lastFolder = r.firstFolder
        openButton.isEnabled = !lastFolder.isEmpty
        for f in r.failures { say("NOT DONE " + f) }
        let line = (r.cancelled ? "Stopped. " : "") + "\(r.copied) shot(s) copied and checked"
            + (r.skipped > 0 ? ", \(r.skipped) ingested before" : "")
            + (r.failures.isEmpty ? "." : ", \(r.failures.count) problem(s) - nothing was lost on the card.")
        say(line)
        summary.stringValue = line
        if r.copied > 0 {
            // The next numbers, as Photo Mechanic does.
            if s.folderTemplate.contains("{") { runSeqField.stringValue = r.nextRunSeq }
            shotSeqField.stringValue = r.nextShotSeq
            save()
        }
        if s.eject && r.failures.isEmpty && !r.cancelled {
            let root = (try? URL(fileURLWithPath: s.source).resourceValues(forKeys: [.volumeURLKey]))?.volume ?? URL(fileURLWithPath: s.source)
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: root)
                say("The card was ejected.")
            } catch {
                say("The card could not be ejected (\(error.localizedDescription)); eject it in the Finder.")
            }
        } else if s.eject {
            say("The card was not ejected: not everything was copied.")
        }
        setSource(source)
    }

    @objc private func openFolder(_ sender: Any?) {
        guard !lastFolder.isEmpty, let app = NSApp.delegate as? AppDelegate else { return }
        _ = app.newWindow(path: lastFolder)
    }

    @objc private func closeOrStop(_ sender: Any?) {
        if let e = engine {
            e.cancel()
            say("Stopping after the file being copied\u{2026}")
            return
        }
        close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if engine != nil {
            engine?.cancel()
            say("Stopping after the file being copied\u{2026} (close again when it has stopped)")
            return false
        }
        return true
    }
}
