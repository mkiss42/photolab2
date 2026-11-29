// IngestWindow.swift  (PhotoLab, after PhotoLab 1's ingest_dialog.py and Photo Mechanic's Ingest)
// File > Ingest... (Cmd-G): what to ingest and how. Tick one card or several (or folders): each becomes
// its own ingest, running at the same time, shown in the Ingest Status panel (IngestManager does the
// work). Presets keep a set of these settings; Auto-ingest starts by itself when a card is inserted.

import AppKit

final class IngestWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSMenuDelegate {
    static var shared: IngestWindow?

    private let sourceStack = NSStackView()
    private var sourceChecks: [(path: String, check: NSButton)] = []
    private var sourcesKnown = Set<String>()
    private var folderSources: [String] = []
    private var scans: [String: String] = [:]        // source -> "312 shots, 14 GB"
    private var firstShot: [String: IngestShot] = [:]
    private let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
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
    private let eraseCheck = NSButton(checkboxWithTitle: "Erase the card when everything was copied and checked", target: nil, action: nil)
    private let autoCheck = NSButton(checkboxWithTitle: "Auto-ingest: start by itself when a card is inserted, with:", target: nil, action: nil)
    private let autoPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let example = NSTextField(labelWithString: "")
    private let message = NSTextField(labelWithString: "")
    private var exampleRec: [String: Any] = [:]
    private var exampleFor = ""
    private var scanGen = 0
    private let d = UserDefaults.standard

    static func show() {
        let w = shared ?? IngestWindow()
        shared = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.refreshSources()
    }

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 640),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Ingest"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 700, height: 520)
        super.init(window: w)
        w.delegate = self
        build()
        load(IngestManager.shared.currentForm)
        if !w.setFrameUsingName("PhotoLabIngest") { w.center() }
        w.setFrameAutosaveName("PhotoLabIngest")
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didMountNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Building

    private func label(_ s: String, _ w: CGFloat = 110) -> NSTextField {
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

    private func button(_ title: String, _ sel: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: sel)
        b.bezelStyle = .rounded
        return b
    }

    private func build() {
        guard let content = window?.contentView else { return }
        for f in [destField, secondField, folderField, renameField] { wide(f) }
        for f in [runSeqField, shotSeqField] { wide(f, 60) }
        destField.placeholderString = "/Volumes/Share/Jobs"
        secondField.placeholderString = "a backup place (another disk)"
        folderField.placeholderString = "{datesort}_{suppcat1}"
        renameField.placeholderString = "{datesort}_{seqn}"
        runSeqField.toolTip = "{seqn} in the folder name: this ingest's number (cards ingested together share it), one more next time. Its digits: 001 gives 001."
        shotSeqField.toolTip = "{seqn} in the file names: the next shot's number, one more per shot (RAW and JPEG of one shot share it; cards ingested together never use a number twice)."
        folderField.toolTip = "Variables are worked out from each shot (and the metadata template's values: {suppcat1} is the template's when it has one). \"/\" makes sub-folders."
        renameField.toolTip = "The new name without extension (each file keeps its own). Off: the names stay. \"/\" makes sub-folders."
        eraseCheck.toolTip = "Only when every file of the card was copied (to both places) and checked, every metadata write worked, nothing was stopped and the card is still there. Any problem: the card stays as it is and Ingest Status says why. Files are deleted permanently."
        for c in [secondCheck, folderCheck, renameCheck, skipCheck, picturesCheck, ejectCheck, autoCheck] {
            c.target = self
            c.action = #selector(changed(_:))
        }
        eraseCheck.target = self
        eraseCheck.action = #selector(eraseToggled(_:))
        for p in [metaPopup, autoPopup] {
            p.target = self
            p.action = #selector(changed(_:))
        }
        metaPopup.menu?.delegate = self
        presetPopup.target = self
        presetPopup.action = #selector(presetChosen(_:))
        sourceStack.orientation = .vertical
        sourceStack.alignment = .leading
        sourceStack.spacing = 4
        example.textColor = NSColor.secondaryLabelColor
        example.lineBreakMode = .byTruncatingMiddle
        example.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.textColor = NSColor.systemRed

        let rows: [NSView] = [
            row([label("Preset:"), presetPopup, button("Save Preset\u{2026}", #selector(savePreset(_:))), button("Delete Preset", #selector(deletePreset(_:)))]),
            row([label("Copy from:"), sourceStack]),
            row([label(""), button("Add Folder\u{2026}", #selector(chooseSource(_:)))]),
            row([label("Copy to:"), destField, button("Choose\u{2026}", #selector(chooseDest(_:)))]),
            row([label(""), secondCheck, secondField, button("Choose\u{2026}", #selector(chooseSecond(_:)))]),
            row([label(""), folderCheck, folderField, VariablesMenu.button()]),
            row([label(""), NSTextField(labelWithString: "{seqn} in the folder name (this ingest's number):"), runSeqField]),
            row([label(""), renameCheck, renameField, VariablesMenu.button()]),
            row([label(""), NSTextField(labelWithString: "{seqn} in the file names, next shot:"), shotSeqField]),
            row([label("Metadata:"), metaPopup]),
            row([label(""), skipCheck]),
            row([label(""), picturesCheck]),
            row([label(""), ejectCheck]),
            row([label(""), eraseCheck]),
            row([label(""), autoCheck, autoPopup]),
            row([label("Example:"), example]),
        ]
        let form = NSStackView(views: rows)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8

        let ingest = NSButton(title: "Ingest", target: self, action: #selector(ingest(_:)))
        ingest.bezelStyle = .rounded
        ingest.keyEquivalent = "\r"
        let status = NSButton(title: "Ingest Status", target: self, action: #selector(showStatus(_:)))
        status.bezelStyle = .rounded
        let close = NSButton(title: "Close", target: self, action: #selector(closeWindow(_:)))
        close.bezelStyle = .rounded
        close.keyEquivalent = "\u{1b}"
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [status, message, close, ingest])
        buttons.orientation = .horizontal

        for v in [form, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            form.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -14),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: form.bottomAnchor, constant: 14),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
    }

    // MARK: The form

    private var form: [String: Any] {
        return ["dest": destField.stringValue, "second": secondField.stringValue, "secondOn": secondCheck.state == .on,
                "folder": folderField.stringValue, "folderOn": folderCheck.state == .on,
                "rename": renameField.stringValue, "renameOn": renameCheck.state == .on,
                "skip": skipCheck.state == .on, "pictures": picturesCheck.state == .on, "eject": ejectCheck.state == .on,
                "erase": eraseCheck.state == .on, "meta": metaChoice]
    }

    private var metaChoice: String {
        let i = metaPopup.indexOfSelectedItem
        if i <= 0 { return "" }
        return i == 1 ? IngestManager.templateName : (metaPopup.titleOfSelectedItem ?? "")
    }

    private func load(_ f: [String: Any]) {
        func str(_ k: String, _ def: String = "") -> String { return f[k] as? String ?? def }
        func on(_ k: String, _ def: Bool = false) -> NSControl.StateValue { return (f[k] as? Bool ?? def) ? .on : .off }
        destField.stringValue = str("dest")
        secondField.stringValue = str("second")
        secondCheck.state = on("secondOn")
        folderField.stringValue = str("folder", "{datesort}")
        folderCheck.state = on("folderOn", true)
        renameField.stringValue = str("rename", "{datesort}_{seqn}")
        renameCheck.state = on("renameOn")
        skipCheck.state = on("skip", true)
        picturesCheck.state = on("pictures")
        ejectCheck.state = on("eject")
        eraseCheck.state = on("erase")
        runSeqField.stringValue = d.string(forKey: "ingest.runSeq") ?? "001"
        shotSeqField.stringValue = d.string(forKey: "ingest.shotSeq") ?? "0001"
        autoCheck.state = d.bool(forKey: "ingest.auto") ? .on : .off
        rebuildMenus(meta: str("meta"))
    }

    private func save() {
        for (k, v) in form { d.set(v, forKey: "ingest." + k) }
        d.set(runSeqField.stringValue, forKey: "ingest.runSeq")
        d.set(shotSeqField.stringValue, forKey: "ingest.shotSeq")
        d.set(autoCheck.state == .on, forKey: "ingest.auto")
        let a = autoPopup.indexOfSelectedItem
        d.set(a <= 0 ? "" : String((autoPopup.titleOfSelectedItem ?? "").dropFirst("preset ".count)), forKey: "ingest.autoPreset")
    }

    private func rebuildMenus(meta: String? = nil) {
        let keepMeta = meta ?? metaChoice
        metaPopup.removeAllItems()
        metaPopup.addItem(withTitle: "None (the files as they are)")
        metaPopup.addItem(withTitle: IngestManager.templateName)
        for n in TemplateSnapshot.presetNames { metaPopup.addItem(withTitle: n) }
        if keepMeta == IngestManager.templateName { metaPopup.selectItem(at: 1) }
        else if !keepMeta.isEmpty, metaPopup.indexOfItem(withTitle: keepMeta) >= 2 { metaPopup.selectItem(withTitle: keepMeta) }
        let presets = IngestManager.shared.presetNames
        let keepPreset = presetPopup.indexOfSelectedItem > 0 ? presetPopup.titleOfSelectedItem : nil
        presetPopup.removeAllItems()
        presetPopup.addItem(withTitle: presets.isEmpty ? "(no presets yet)" : "Choose a preset\u{2026}")
        for n in presets { presetPopup.addItem(withTitle: n) }
        if let k = keepPreset, presetPopup.indexOfItem(withTitle: k) > 0 { presetPopup.selectItem(withTitle: k) }
        let autoName = d.string(forKey: "ingest.autoPreset") ?? ""
        autoPopup.removeAllItems()
        autoPopup.addItem(withTitle: "these settings")
        for n in presets { autoPopup.addItem(withTitle: "preset " + n) }
        if !autoName.isEmpty, autoPopup.indexOfItem(withTitle: "preset " + autoName) > 0 { autoPopup.selectItem(withTitle: "preset " + autoName) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Template presets made meanwhile show at once; the choice is kept.
        if menu === metaPopup.menu { rebuildMenus() }
    }

    // MARK: Presets

    @objc private func presetChosen(_ sender: Any?) {
        guard presetPopup.indexOfSelectedItem > 0, let n = presetPopup.titleOfSelectedItem, let p = IngestManager.shared.preset(n) else { return }
        load(p)
        presetPopup.selectItem(withTitle: n)
        save()
        updateExample()
        message.stringValue = ""
    }

    @objc private func savePreset(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Save these ingest settings as a preset"
        a.informativeText = "Name of the preset (one with the same name is replaced). The {seqn} numbers are not part of a preset: they go on from ingest to ingest."
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        if presetPopup.indexOfSelectedItem > 0 { tf.stringValue = presetPopup.titleOfSelectedItem ?? "" }
        a.accessoryView = tf
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tf
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let name = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        IngestManager.shared.savePreset(name, form)
        rebuildMenus()
        presetPopup.selectItem(withTitle: name)
    }

    @objc private func deletePreset(_ sender: Any?) {
        guard presetPopup.indexOfSelectedItem > 0, let n = presetPopup.titleOfSelectedItem else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = "Delete the ingest preset \u{201C}\(n)\u{201D}?"
        a.informativeText = "Only the preset is deleted."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        IngestManager.shared.deletePreset(n)
        if d.string(forKey: "ingest.autoPreset") == n { d.set("", forKey: "ingest.autoPreset") }
        presetPopup.selectItem(at: 0)
        rebuildMenus()
    }

    // MARK: Sources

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

    static func dcim(_ card: String) -> String {
        let p = Paths.join(card, "DCIM")
        return FileManager.default.fileExists(atPath: p) ? p : card
    }

    /// The card's identity for "ingested before": its volume UUID (else its name).
    static func cardID(_ path: String) -> String {
        let u = URL(fileURLWithPath: path)
        let v = try? u.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return v?.volumeUUIDString ?? v?.volumeName ?? Paths.parent(path)
    }

    @objc private func volumesChanged(_ n: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let s = self, s.window?.isVisible == true else { return }
            s.refreshSources()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshSources() }

    private func refreshSources() {
        let ticked = Set(sourceChecks.filter { $0.check.state == .on }.map { $0.path })
        let all = IngestWindow.cards().map { IngestWindow.dcim($0) } + folderSources
        for v in sourceStack.arrangedSubviews { sourceStack.removeArrangedSubview(v); v.removeFromSuperview() }
        sourceChecks = []
        for p in all where !sourceChecks.contains(where: { $0.path == p }) {
            let c = NSButton(checkboxWithTitle: "", target: self, action: #selector(sourceTicked(_:)))
            // A card or folder seen for the first time is ticked; the ticks you set stay.
            c.state = (ticked.contains(p) || !sourcesKnown.contains(p)) ? .on : .off
            sourcesKnown.insert(p)
            sourceChecks.append((p, c))
            sourceStack.addArrangedSubview(c)
            title(c, p)
            if scans[p] == nil { scan(p) }
        }
        if all.isEmpty {
            let l = NSTextField(labelWithString: "No card. Insert one, or add a folder.")
            l.textColor = NSColor.secondaryLabelColor
            sourceStack.addArrangedSubview(l)
        }
        updateExample()
    }

    private func title(_ c: NSButton, _ p: String) {
        let isCard = !folderSources.contains(p)
        let name = isCard ? Paths.lastComponent(Paths.lastComponent(p) == "DCIM" ? Paths.parent(p) : p) : p
        c.title = (isCard ? "Card: " : "Folder: ") + name + " \u{2013} " + (scans[p] ?? "looking\u{2026}")
    }

    private func scan(_ p: String) {
        scans[p] = nil
        let only = picturesCheck.state == .on
        let g = scanGen
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sh = IngestPlan.shots(IngestEngine.scan(p), onlyPictures: only)
            let card = IngestWindow.cardID(p)
            let before = sh.filter { s in s.files.allSatisfyCompat { IngestManager.shared.journal.isDone(card, $0) } }.count
            let bytes = sh.reduce(Int64(0)) { $0 + $1.bytes }
            let text = "\(sh.count) shot\(sh.count == 1 ? "" : "s"), \(FileOperations.sizeWords(bytes))" + (before > 0 ? " (\(before) ingested before)" : "")
            DispatchQueue.main.async {
                guard let s = self, s.scanGen == g else { return }
                s.scans[p] = text
                if let f = sh.first { s.firstShot[p] = f }
                for sc in s.sourceChecks where sc.path == p { s.title(sc.check, p) }
                s.updateExample()
            }
        }
    }

    @objc private func sourceTicked(_ sender: Any?) { updateExample() }

    @objc private func chooseSource(_ sender: Any?) {
        guard let p = pickFolder("Choose a folder (or card) to copy from") else { return }
        if !folderSources.contains(p) { folderSources.append(p) }
        refreshSources()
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

    private var tickedSources: [String] { return sourceChecks.filter { $0.check.state == .on }.map { $0.path } }

    // MARK: Example

    private func updateExample() {
        guard let src = tickedSources.first, let first = firstShot[src] else { example.stringValue = ""; return }
        let s = IngestManager.settings(form, source: src)
        if exampleFor != first.primary.path {
            exampleFor = first.primary.path
            exampleRec = [:]
            var tx = [s.folderTemplate, s.renameTemplate, "{make}"]
            if let t = s.template { tx += Array(t.values.values) }
            let p = first.primary.path
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let r = TemplateReads.records([p], texts: tx)[p] ?? [:]
                DispatchQueue.main.async {
                    guard let w = self, w.exampleFor == p else { return }
                    w.exampleRec = r
                    w.updateExample()
                }
            }
        }
        let typed = s.template.map { $0.values.filter { !$0.value.isEmpty } } ?? [:]
        let run = IngestPlan.seq(runSeqField.stringValue), shot = IngestPlan.seq(shotSeqField.stringValue)
        let t = IngestPlan.target(first, settings: s, rec: exampleRec, typed: typed, runSeq: run.value, runWidth: run.width,
                                  shotSeq: shot.value, shotWidth: shot.width, now: Date())
        let dest = s.destination.isEmpty ? "(destination)" : s.destination
        let dir = t.dirParts.reduce(dest) { Paths.join($0, $1) }
        example.stringValue = Paths.join(dir, t.stem + (first.primary.ext.isEmpty ? "" : "." + first.primary.ext))
    }

    @objc private func changed(_ sender: Any?) {
        save()
        message.stringValue = ""
        if sender as AnyObject? === picturesCheck {
            scanGen += 1
            scans = [:]
            firstShot = [:]
            refreshSources()
            return
        }
        updateExample()
    }

    @objc private func eraseToggled(_ sender: Any?) {
        if eraseCheck.state == .on {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = "Erase cards after ingest?"
            a.informativeText = "After an ingest where every file was copied to every place and checked, every metadata write worked, nothing was stopped and the card is still connected, the card's ingested files are deleted permanently (not to the Trash). After any problem the card stays as it is and Ingest Status says why. Shots ingested before (skipped) stay on the card."
            a.addButton(withTitle: "Erase Cards After Ingest")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { eraseCheck.state = .off }
        }
        changed(nil)
    }

    func controlTextDidChange(_ obj: Notification) { changed(nil) }

    // MARK: Ingest

    @objc private func ingest(_ sender: Any?) {
        save()
        let src = tickedSources
        if src.isEmpty { message.stringValue = "Tick a card (or add a folder) to copy from."; return }
        let p = IngestManager.shared.start(sources: src, form: form)
        if !p.isEmpty { message.stringValue = p; return }
        message.stringValue = ""
        close()
    }

    @objc private func showStatus(_ sender: Any?) { IngestStatusWindow.show() }
    @objc private func closeWindow(_ sender: Any?) { close() }

    func windowWillClose(_ notification: Notification) { save() }
}
