// PhotoInfoPanel.swift  (PhotoLab alpha.95: File Info, as Photo Mechanic's Info panel)
// The text beside the preview (and in the combo window's info column): a preset with {variables}
// (InfoTemplate, MetaTemplate) worked out for the picture shown. A menu under it picks the preset;
// Customize... edits the presets (InfoPresetEditor).
//
// IO (user: gunning through shots must not start a storm of metadata reads):
//  - nothing is read until the selection has rested 150 ms; a newer picture drops older waiting work;
//  - one read at a time, off the main thread; work for a picture no longer shown is skipped;
//  - only what the preset needs: the description fields with PhotoLab's own reader (the current file:
//    sidecar or picture, the S6 rule) and the camera details with one ExifTool request (-fast), each
//    only when the preset has such a variable;
//  - remembered per picture (path + size + date; 400 pictures); a metadata write by PhotoLab (a pane,
//    a plugin, the face tools, the lab) forgets just those pictures.

import AppKit

extension Notification.Name {
    /// The File Info presets or a panel's choice changed (main thread).
    static let photoLabInfoPresetsChanged = Notification.Name("PhotoLabInfoPresetsChanged")
}

// MARK: - Presets (app settings)

enum InfoPresets {
    static let key = "fileInfo.presets"
    /// "All Details" in the combo window's menu: the inspector's own sections instead of a preset.
    static let detailsChoice = "\u{0001}details"

    static var all: [InfoPreset] {
        get { return InfoTemplate.decode(UserDefaults.standard.array(forKey: key)) }
        set {
            UserDefaults.standard.set(InfoTemplate.encode(newValue.isEmpty ? InfoTemplate.builtIn : newValue), forKey: key)
            NotificationCenter.default.post(name: .photoLabInfoPresetsChanged, object: nil)
        }
    }

    /// The preset chosen for a place ("preview", "combo"); the first preset when none or gone.
    static func chosen(_ place: String) -> String {
        let n = UserDefaults.standard.string(forKey: "fileInfo.preset." + place) ?? ""
        if n == detailsChoice { return n }
        let list = all
        return list.contains(where: { $0.name == n }) ? n : (list.first?.name ?? InfoTemplate.defaultName)
    }

    static func choose(_ name: String, for place: String) {
        UserDefaults.standard.set(name, forKey: "fileInfo.preset." + place)
        NotificationCenter.default.post(name: .photoLabInfoPresetsChanged, object: nil)
    }

    /// alpha.97 (Import PhotoLab Data): a preset from another Mac - replacing the one of its name, or beside
    /// it under a new name ("X (imported)"). Any thread; the panels hear of it on the main thread.
    static func importPreset(_ p: InfoPreset, keepBoth: Bool) {
        var list = InfoTemplate.decode(UserDefaults.standard.array(forKey: key))
        if let i = list.firstIndex(where: { $0.name == p.name }) {
            if keepBoth {
                let taken = Set(list.map { $0.name.lowercased() })
                list.append(InfoPreset(name: DataTransfer.importedName(p.name, taken: taken), text: p.text))
            } else {
                list[i] = p
            }
        } else {
            list.append(p)
        }
        UserDefaults.standard.set(InfoTemplate.encode(list), forKey: key)
        DispatchQueue.main.async { NotificationCenter.default.post(name: .photoLabInfoPresetsChanged, object: nil) }
    }

    static func text(_ name: String) -> String {
        return all.first(where: { $0.name == name })?.text ?? InfoTemplate.defaultText
    }

    /// Preview: File Info shown beside the picture (View menu; on by default).
    static var previewShowsInfo: Bool {
        get { return UserDefaults.standard.object(forKey: "fileInfo.previewShown") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "fileInfo.previewShown") }
    }
}

// MARK: - Reading (one queue, remembered per picture)

final class PhotoInfoStore {
    static let shared = PhotoInfoStore()

    private struct CameraRec { let tags: Set<String>; let rec: [String: Any] }
    private let fields = MetaCache<[String: Any]>(limit: 400)
    private let camera = MetaCache<CameraRec>(limit: 400)
    private let queue = DispatchQueue(label: "photolab.fileinfo", qos: .userInitiated)
    private var observers: [NSObjectProtocol] = []
    /// The last picture read (Customize... shows its result while you type).
    private(set) var last: (path: String, rec: [String: Any])?

    private init() {
        let nc = NotificationCenter.default
        // A write by PhotoLab: those pictures are read again when next shown (only those).
        observers.append(nc.addObserver(forName: MetaPending.changed, object: nil, queue: .main) { [weak self] n in
            self?.forget(n.userInfo?["paths"] as? [String] ?? [])
        })
        observers.append(nc.addObserver(forName: .photoLabFilesWritten, object: nil, queue: .main) { [weak self] n in
            self?.forget(n.userInfo?["files"] as? [String] ?? [])
        })
    }

    private func forget(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        for p in paths { fields.remove(p); camera.remove(p) }
        NotificationCenter.default.post(name: PhotoInfoStore.forgotten, object: nil, userInfo: ["paths": paths])
    }
    static let forgotten = Notification.Name("PhotoLabFileInfoForgotten")

    /// Pictures only, on a real drive or share (not Archives' virtual places, not FTP).
    static func readable(_ e: FileEntry) -> Bool {
        return e.kind == .file && PhotoFormats.isImage(e.name) && e.path.hasPrefix("/") && !e.path.hasPrefix("/.photolab")
            && !VirtualPlaces.isVirtual(e.path)
    }

    /// What is remembered for `e`, if it is all that `needs` asks for (main thread; no reads).
    func cached(_ e: FileEntry, needs: (fields: Bool, camera: Bool), tags: [String]) -> [String: Any]? {
        // alpha.136 Elvis: the asset's Elvis record, as the file's own tags (fields Elvis keeps in files).
        if ElvisCatalog.isElvis(e.path) {
            if e.kind == .directory || (!needs.fields && !needs.camera) { return [:] }
            return ElvisCatalog.shared.cachedRecord(e.path).map { ElvisCatalog.templateRecord($0, fields: ElvisCatalog.shared.fields) }
        }
        guard PhotoInfoStore.readable(e) else { return [:] }
        var rec: [String: Any] = [:]
        if needs.camera {
            guard let c = camera.get(e.path, size: e.size, modified: e.modified), Set(tags).isSubset(of: c.tags) else { return nil }
            rec = c.rec
        }
        if needs.fields {
            guard let f = fields.get(e.path, size: e.size, modified: e.modified) else { return nil }
            for (k, v) in f { rec[k] = v }
        }
        return rec
    }

    /// Reads what is missing (background, one at a time), then `done` on the main thread. Nothing is read
    /// once `wanted` says no.
    func load(_ e: FileEntry, needs: (fields: Bool, camera: Bool), tags: [String], wanted: @escaping () -> Bool,
              done: @escaping ([String: Any]) -> Void) {
        if ElvisCatalog.isElvis(e.path) {
            let path = e.path
            Elvis.queue.async {
                guard wanted() else { return }
                let md = ElvisCatalog.shared.record(path).metadata ?? [:]
                let rec = ElvisCatalog.templateRecord(md, fields: ElvisCatalog.shared.fields)
                DispatchQueue.main.async { if wanted() { done(rec) } }
            }
            return
        }
        guard PhotoInfoStore.readable(e) else { DispatchQueue.main.async { done([:]) }; return }
        let path = e.path, size = e.size, mod = e.modified
        queue.async { [weak self] in
            guard let s = self, wanted() else { return }
            var rec: [String: Any] = [:]
            if needs.camera {
                if let c = s.camera.get(path, size: size, modified: mod), Set(tags).isSubset(of: c.tags) {
                    rec = c.rec
                } else if let tool = App.ops.metadataTool {
                    let r = tool.read(["-fast"] + tags, files: [path])[path] ?? [:]
                    s.camera.put(path, size: size, modified: mod, CameraRec(tags: Set(tags), rec: r))
                    rec = r
                }
            }
            if needs.fields && wanted() {
                var f = s.fields.get(path, size: size, modified: mod)
                if f == nil {
                    let file = MetaPlan.currentFile(for: path).file
                    let r = App.ops.readMetadataValues([file])[file] ?? [:]
                    s.fields.put(path, size: size, modified: mod, r)
                    f = r
                }
                for (k, v) in f ?? [:] { rec[k] = v }
            }
            DispatchQueue.main.async {
                s.last = (path, rec)
                if wanted() { done(rec) }
            }
        }
    }

    func clearMemory() { fields.removeAll(); camera.removeAll() }
}

// MARK: - The panel

final class PhotoInfoView: FillView {
    let place: String
    let offersDetails: Bool
    let textView = NSTextView()
    private let scroll = NSScrollView()
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var customize: ThemedButton!
    private var pending: DispatchWorkItem?
    private var generation = 0 { didSet { latest.value = generation } }
    private let latest = AtomicInt()
    private(set) var entry: FileEntry?
    private var observers: [NSObjectProtocol] = []
    /// Called when the menu switches between a preset and All Details (combo window).
    var onChoiceChanged: (() -> Void)?

    static let settle: TimeInterval = 0.15

    init(place: String, offersDetails: Bool) {
        self.place = place
        self.offersDetails = offersDetails
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.verticalScroller = ThemedScroller()
        popup.controlSize = .small
        popup.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        popup.target = self
        popup.action = #selector(choiceMade(_:))
        popup.toolTip = "The File Info preset shown here"
        customize = makeButton("Customize\u{2026}", self, #selector(openEditor(_:)), tip: "Edit the File Info presets: the text with {variables}, as Photo Mechanic's")
        for v in [scroll, popup, customize!] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let soft = [
            popup.trailingAnchor.constraint(lessThanOrEqualTo: customize.leadingAnchor, constant: -6),
            customize.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ]
        for c in soft { c.priority = NSLayoutConstraint.Priority(rawValue: 700) }
        NSLayoutConstraint.activate(soft + [
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: popup.topAnchor, constant: -4),
            popup.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            popup.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            customize.centerYAnchor.constraint(equalTo: popup.centerYAnchor),
        ])
        popup.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        customize.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 600), for: .horizontal)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .photoLabInfoPresetsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let s = self else { return }
            s.fillMenu()
            s.onChoiceChanged?()
            if !s.showsDetails, let e = s.entry { s.show(e, settle: false) }
        })
        observers.append(nc.addObserver(forName: PhotoInfoStore.forgotten, object: nil, queue: .main) { [weak self] n in
            guard let s = self, !s.showsDetails, let e = s.entry, (n.userInfo?["paths"] as? [String] ?? []).contains(e.path) else { return }
            s.show(e, settle: true)
        })
        fillMenu()
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }

    /// The combo window's "All Details": the inspector's sections in this text view.
    var showsDetails: Bool { return offersDetails && InfoPresets.chosen(place) == InfoPresets.detailsChoice }

    private func fillMenu() {
        popup.removeAllItems()
        let chosen = InfoPresets.chosen(place)
        for p in InfoPresets.all { popup.addItem(withTitle: p.name) }
        if offersDetails {
            popup.menu?.addItem(NSMenuItem.separator())
            popup.addItem(withTitle: "All Details")
            popup.lastItem?.representedObject = InfoPresets.detailsChoice
        }
        if chosen == InfoPresets.detailsChoice, let last = popup.lastItem { popup.select(last) } else { popup.selectItem(withTitle: chosen) }
    }

    @objc private func choiceMade(_ sender: Any?) {
        guard let item = popup.selectedItem else { return }
        InfoPresets.choose(item.representedObject as? String ?? item.title, for: place)
    }

    @objc private func openEditor(_ sender: Any?) {
        let c = InfoPresets.chosen(place)
        InfoPresetEditor.show(place: place, selecting: c == InfoPresets.detailsChoice ? nil : c)
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        fillColor = .clear
        customize.applyTheme("Customize\u{2026}")
        textView.textColor = tm.text
        textView.font = tm.smallFont
        if let e = entry, !showsDetails { show(e, settle: false) }
    }

    /// Nothing to show: waiting work dropped.
    func clearInfo() {
        pending?.cancel()
        generation += 1
        entry = nil
        textView.alphaValue = 1
        if !showsDetails { setText("") }
    }

    /// Show `e` (nil: nothing). Read after the selection has rested (`settle`), unless remembered.
    func show(_ e: FileEntry?, settle: Bool = true) {
        pending?.cancel()
        generation += 1
        let gen = generation
        entry = e
        guard let e = e else { setText(""); return }
        let text = InfoPresets.text(InfoPresets.chosen(place))
        let needs = InfoTemplate.needs(text)
        let tags = needs.camera ? MetaTemplate.extraTags([text]) : []
        if let rec = PhotoInfoStore.shared.cached(e, needs: needs, tags: tags) {
            render(e, rec: rec, text: text)
            return
        }
        textView.alphaValue = 0.4            // the previous picture's info, dimmed, until this one's is read
        let flag = latest
        let item = DispatchWorkItem { [weak self] in
            guard let s = self, s.generation == gen else { return }
            PhotoInfoStore.shared.load(e, needs: needs, tags: tags, wanted: { flag.value == gen }) { [weak self] rec in
                guard let s = self, s.generation == gen else { return }
                s.render(e, rec: rec, text: text)
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (settle ? PhotoInfoView.settle : 0), execute: item)
    }

    private func render(_ e: FileEntry, rec: [String: Any], text: String) {
        textView.alphaValue = 1
        // alpha.136: Elvis assets by their Elvis path ({folder}, {folderpath} as in Elvis)
        let path = ElvisCatalog.isElvis(e.path) ? ElvisCatalog.elvisPath(e.path) : e.path
        setText(InfoTemplate.render(text, rec: rec, path: path, colorNames: Prefs.colorClassNames))
    }

    private func setText(_ s: String) {
        let tm = ThemeManager.shared
        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 1
        textView.textStorage?.setAttributedString(NSAttributedString(string: s, attributes: [
            .font: tm.smallFont, .foregroundColor: tm.text, .paragraphStyle: para]))
        textView.scroll(NSPoint.zero)
    }

    /// The combo window's All Details: the inspector draws its sections here.
    func setDetails(_ a: NSAttributedString) {
        textView.alphaValue = 1
        textView.textStorage?.setAttributedString(a)
        textView.scroll(NSPoint.zero)
    }

    var plainText: String { return textView.string }
}

// MARK: - Customize...: the presets

final class InfoPresetEditor: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSTextFieldDelegate {
    private static var current: InfoPresetEditor?

    static func show(place: String, selecting name: String?) {
        let w = current ?? InfoPresetEditor(place: place)
        current = w
        w.place = place
        w.reload(select: name)
        w.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        w.window?.makeKeyAndOrderFront(nil)
    }

    private var place = "preview"
    private var presets: [InfoPreset] = []
    private let table = NSTableView()
    private let nameField = NSTextField()
    private let textView = NSTextView()
    private let preview = NSTextField(wrappingLabelWithString: "")
    private let variables = NSPopUpButton(frame: .zero, pullsDown: true)
    private var saveSoon: DispatchWorkItem?

    private init(place: String) {
        self.place = place
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "File Info Presets"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 620, height: 400)
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabFileInfoPresets") { w.center() }
        w.setFrameAutosaveName("PhotoLabFileInfoPresets")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let c = window?.contentView else { return }
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("n"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        let tscroll = NSScrollView()
        tscroll.documentView = table
        tscroll.hasVerticalScroller = true
        tscroll.borderType = .bezelBorder
        let add = NSButton(title: "+", target: self, action: #selector(addPreset(_:)))
        let remove = NSButton(title: "\u{2212}", target: self, action: #selector(removePreset(_:)))
        let dup = NSButton(title: "Duplicate", target: self, action: #selector(duplicatePreset(_:)))
        let restore = NSButton(title: "Add Built-in Presets", target: self, action: #selector(restoreBuiltIn(_:)))
        restore.toolTip = "Adds PhotoLab's own presets again (the Photo Mechanic one among them) - yours are kept."
        for b in [add, remove, dup, restore] { b.bezelStyle = .rounded; b.controlSize = .small; b.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize) }
        let buttons = NSStackView(views: [add, remove, dup])
        buttons.spacing = 4

        nameField.placeholderString = "Preset name"
        nameField.delegate = self
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = NSFont.userFixedPitchFont(ofSize: 12)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.delegate = self
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 4, height: 4)
        let xscroll = NSScrollView()
        xscroll.documentView = textView
        xscroll.hasVerticalScroller = true
        xscroll.borderType = .bezelBorder

        variables.addItem(withTitle: "Insert Variable")
        for g in MetaTemplate.menu {
            let sub = NSMenu()
            for (title, token) in g.items {
                let mi = NSMenuItem(title: "\(title)   \(token)", action: #selector(insertVariable(_:)), keyEquivalent: "")
                mi.target = self
                mi.representedObject = token
                sub.addItem(mi)
            }
            let gi = NSMenuItem(title: g.group, action: nil, keyEquivalent: "")
            gi.submenu = sub
            variables.menu?.addItem(gi)
        }
        variables.controlSize = .small
        let help = NSTextField(wrappingLabelWithString: "Variables in {braces}, as in Photo Mechanic (its short forms work: {modl} {snum} {fnum} {f} {shut} {comp} {fcmp} {prgm} {fmod} {baln} {icc}). A line whose variables are all empty is left out. Camera details are read only when a preset has them.")
        help.font = NSFont.systemFont(ofSize: 11)
        help.textColor = NSColor.secondaryLabelColor
        let pvTitle = NSTextField(labelWithString: "With the picture shown last:")
        pvTitle.font = NSFont.systemFont(ofSize: 11)
        pvTitle.textColor = NSColor.secondaryLabelColor
        preview.font = NSFont.systemFont(ofSize: 11)
        preview.isSelectable = true
        preview.preferredMaxLayoutWidth = 500
        help.preferredMaxLayoutWidth = 520
        let pscroll = NSScrollView()
        let pdoc = FlippedView()
        pdoc.translatesAutoresizingMaskIntoConstraints = false
        preview.translatesAutoresizingMaskIntoConstraints = false
        pdoc.addSubview(preview)
        pscroll.documentView = pdoc
        pscroll.hasVerticalScroller = true
        pscroll.borderType = .bezelBorder
        pscroll.drawsBackground = false
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: pdoc.topAnchor, constant: 4),
            preview.leadingAnchor.constraint(equalTo: pdoc.leadingAnchor, constant: 6),
            preview.trailingAnchor.constraint(equalTo: pdoc.trailingAnchor, constant: -6),
            preview.bottomAnchor.constraint(equalTo: pdoc.bottomAnchor, constant: -4),
            pdoc.widthAnchor.constraint(equalTo: pscroll.contentView.widthAnchor),
        ])

        for v in [tscroll, buttons, restore, nameField, variables, xscroll, help, pvTitle, pscroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(v)
        }
        NSLayoutConstraint.activate([
            tscroll.topAnchor.constraint(equalTo: c.topAnchor, constant: 12),
            tscroll.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 12),
            tscroll.widthAnchor.constraint(equalToConstant: 190),
            tscroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -6),
            buttons.leadingAnchor.constraint(equalTo: tscroll.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: restore.topAnchor, constant: -6),
            restore.leadingAnchor.constraint(equalTo: tscroll.leadingAnchor),
            restore.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -12),
            nameField.topAnchor.constraint(equalTo: c.topAnchor, constant: 12),
            nameField.leadingAnchor.constraint(equalTo: tscroll.trailingAnchor, constant: 12),
            nameField.trailingAnchor.constraint(equalTo: variables.leadingAnchor, constant: -8),
            variables.centerYAnchor.constraint(equalTo: nameField.centerYAnchor),
            variables.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -12),
            xscroll.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 8),
            xscroll.leadingAnchor.constraint(equalTo: nameField.leadingAnchor),
            xscroll.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -12),
            xscroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            help.topAnchor.constraint(equalTo: xscroll.bottomAnchor, constant: 6),
            help.leadingAnchor.constraint(equalTo: xscroll.leadingAnchor),
            help.trailingAnchor.constraint(equalTo: xscroll.trailingAnchor),
            pvTitle.topAnchor.constraint(equalTo: help.bottomAnchor, constant: 8),
            pvTitle.leadingAnchor.constraint(equalTo: xscroll.leadingAnchor),
            pscroll.topAnchor.constraint(equalTo: pvTitle.bottomAnchor, constant: 4),
            pscroll.leadingAnchor.constraint(equalTo: xscroll.leadingAnchor),
            pscroll.trailingAnchor.constraint(equalTo: xscroll.trailingAnchor),
            pscroll.heightAnchor.constraint(equalTo: xscroll.heightAnchor, multiplier: 0.8),
            pscroll.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -12),
        ])
        nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    private func reload(select: String?) {
        presets = InfoPresets.all
        table.reloadData()
        let i = select.flatMap { n in presets.firstIndex { $0.name == n } } ?? 0
        if !presets.isEmpty { table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false); table.scrollRowToVisible(i) }
        showSelected()
    }

    private var selected: Int? {
        let r = table.selectedRow
        return r >= 0 && r < presets.count ? r : nil
    }

    private func showSelected() {
        guard let i = selected else { nameField.stringValue = ""; textView.string = ""; updatePreview(); return }
        nameField.stringValue = presets[i].name
        textView.string = presets[i].text
        updatePreview()
    }

    private func updatePreview() {
        guard let i = selected else { preview.stringValue = ""; return }
        if let l = PhotoInfoStore.shared.last {
            preview.stringValue = InfoTemplate.render(presets[i].text, rec: l.rec, path: l.path, colorNames: Prefs.colorClassNames)
        } else {
            preview.stringValue = "(Show a picture in the preview first.)"
        }
    }

    /// Saved a moment after typing stops; the panels follow.
    private func changed() {
        updatePreview()
        saveSoon?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.save() }
        saveSoon = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func save() {
        saveSoon?.cancel()
        saveSoon = nil
        let old = InfoPresets.all
        guard old != presets else { return }
        // A renamed preset stays chosen where it was.
        for (o, n) in zip(old, presets) where o.name != n.name && old.count == presets.count {
            for p in ["preview", "combo"] where UserDefaults.standard.string(forKey: "fileInfo.preset." + p) == o.name {
                UserDefaults.standard.set(n.name, forKey: "fileInfo.preset." + p)
            }
        }
        InfoPresets.all = presets
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return presets.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let tf = NSTextField(labelWithString: presets[row].name)
        tf.lineBreakMode = .byTruncatingTail
        return tf
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        save()
        showSelected()
        if let i = selected { InfoPresets.choose(presets[i].name, for: place) }
    }

    func textDidChange(_ notification: Notification) {
        guard let i = selected, (notification.object as? NSTextView) === textView else { return }
        presets[i].text = textView.string
        changed()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let i = selected else { return }
        let n = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !presets.enumerated().contains(where: { $0.offset != i && $0.element.name == n }) else { return }
        presets[i].name = n
        table.reloadData(forRowIndexes: IndexSet(integer: i), columnIndexes: IndexSet(integer: 0))
        changed()
    }

    @objc private func insertVariable(_ sender: NSMenuItem) {
        guard let token = sender.representedObject as? String, selected != nil else { return }
        window?.makeFirstResponder(textView)
        textView.insertText(token, replacementRange: textView.selectedRange())
    }

    @objc private func addPreset(_ sender: Any?) {
        save()
        presets.append(InfoPreset(name: InfoTemplate.uniqueName("New Preset", in: presets), text: "{filename}\n"))
        save()
        reload(select: presets.last?.name)
    }

    @objc private func duplicatePreset(_ sender: Any?) {
        guard let i = selected else { return }
        save()
        var p = presets[i]
        p.name = InfoTemplate.uniqueName("Copy of " + p.name, in: presets)
        presets.insert(p, at: i + 1)
        save()
        reload(select: p.name)
    }

    @objc private func removePreset(_ sender: Any?) {
        guard let i = selected, presets.count > 1 else { NSSound.beep(); return }
        presets.remove(at: i)
        save()
        reload(select: presets[max(0, i - 1)].name)
    }

    @objc private func restoreBuiltIn(_ sender: Any?) {
        save()
        for b in InfoTemplate.builtIn where !presets.contains(where: { $0.name == b.name }) { presets.append(b) }
        save()
        reload(select: presets.first?.name)
    }

    func windowWillClose(_ notification: Notification) {
        save()
        InfoPresetEditor.current = nil
    }
}
