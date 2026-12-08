// Inspector.swift
// Optional right-hand panel: preview, file facts at once, then photo metadata loaded in the background.
// Read-only. Works only while it is shown, waits for the selection to settle, and never reads a
// file's metadata twice unless the file changed (size or modified date).

import AppKit

final class InspectorController: NSObject, NSTextViewDelegate {
    static let width: CGFloat = 300

    let view = InspectorPane()
    private let imageView = NSImageView()
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    /// alpha.72 (user): a small spinner in the Size slot while a folder's size is worked out.
    static let pending = "\u{2007}\u{2007}\u{2007}\u{2007}"
    private let sizeSpinner: NSProgressIndicator = {
        let p = NSProgressIndicator()
        p.style = .spinning
        p.controlSize = .small
        p.isIndeterminate = true
        p.isDisplayedWhenStopped = false
        p.frame = NSRect(x: 0, y: 0, width: 14, height: 14)
        return p
    }()
    private var copyButton: ThemedButton!
    /// 0.16 Glass under the Info panel.
    private var glass: GlassBacking?
    private var exifButton: ThemedButton!

    private var generation = 0 {
        didSet { latest.value = generation }
    }
    /// Same number as `generation`, readable from the background queue so stale work is skipped.
    private let latest = AtomicInt()
    private var pending: DispatchWorkItem?
    private let work = DispatchQueue(label: "find.inspector", qos: .userInitiated)
    private static let metaCache = MetaCache<[MetaSection]>(limit: 300)
    private static let thumbCache = NSCache<NSString, NSImage>()

    /// Clear All Disposable Caches.
    static func clearMemory() {
        metaCache.removeAll()
        thumbCache.removeAllObjects()
    }
    static var memoryCount: Int { return metaCache.count }

    /// What is shown now, as plain sections (also used for Copy Info).
    private var sections: [MetaSection] = []
    private var shownPath: String?
    private var shownEntry: FileEntry?
    private var image: NSImage?

    /// Get Info windows count a folder's size; the side panel doesn't (it changes with every click).
    /// alpha.72 (user): the side panel shows folder sizes too (counted in the background, stopped when the
    /// selection changes; only the folder's own drive - never into other drives or shares).
    /// alpha.81 (user: counting took long and read the whole tree over the network): folders are counted
    /// only when the Size row's "Calculate" is clicked - in the side panels and Get Info alike. A result is
    /// remembered for the session (per folder) with "Count again".
    var countsFolderSizes = true
    private let previewHeight: CGFloat
    /// The link shown after the Size value ("Calculate" / "Count again"), nil for none.
    private var sizeLink: String?
    /// What "Calculate" counts now: the folder shown, or the folders of a selection with the files' total.
    private var sizeJob: (dirs: [String], bytes: Int64, files: Int, single: Bool)?
    private static var sizeMemo: [String: String] = [:]
    private static let sizeURL = "photolab-size:count"

    /// alpha.95 (user): the combo window's info column shows File Info (a preset, as beside the preview) for
    /// a picture; its menu's "All Details" brings back the sections below. nil elsewhere.
    private(set) var photoInfo: PhotoInfoView?
    /// The File Info text is what is shown now (not the sections).
    private var templateShown = false

    init(previewHeight: CGFloat = 190) {
        self.previewHeight = previewHeight
        super.init()
        InspectorController.thumbCache.countLimit = 80
        build()
    }

    private func build() {
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 10, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.verticalScroller = ThemedScroller()

        copyButton = makeButton("Copy Info", self, #selector(copyInfo(_:)), tip: "Copy everything shown here as plain text")
        exifButton = makeButton("All Metadata (ExifTool)", self, #selector(runExifTool(_:)),
                                tip: "List every tag ExifTool can read (read-only)")
        for v in [imageView, scroll, copyButton, exifButton] as [NSView] {
            view.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        // Horizontal insets may give way (the pane is 0 wide while hidden); vertical ones are fixed.
        let soft: [NSLayoutConstraint] = [
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 11),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            copyButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            exifButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
        ]
        for c in soft { c.priority = NSLayoutConstraint.Priority(rawValue: 700) }
        NSLayoutConstraint.activate(soft + [
            imageView.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            imageView.heightAnchor.constraint(equalToConstant: previewHeight),
            scroll.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: copyButton.topAnchor, constant: -4),
            copyButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            exifButton.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
        ])
        imageView.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        imageView.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        imageView.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .vertical)
        for b in [copyButton!, exifButton!] {
            b.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 600), for: .horizontal)
        }
        applyTheme()
    }

    /// alpha.95: File Info in place of the sections' text (the combo window). Its menu and Customize button sit
    /// under the text; the sections are drawn into its text view when All Details is chosen or for anything
    /// that is not a picture.
    func enablePhotoInfo() {
        guard photoInfo == nil else { return }
        let pi = PhotoInfoView(place: "combo", offersDetails: true)
        pi.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pi)
        scroll.isHidden = true
        let soft = [pi.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 1),
                    pi.trailingAnchor.constraint(equalTo: view.trailingAnchor)]
        for c in soft { c.priority = NSLayoutConstraint.Priority(rawValue: 700) }
        NSLayoutConstraint.activate(soft + [
            pi.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 6),
            pi.bottomAnchor.constraint(equalTo: copyButton.topAnchor, constant: -4),
        ])
        pi.textView.delegate = self
        pi.textView.linkTextAttributes = textView.linkTextAttributes
        pi.onChoiceChanged = { [weak self] in
            guard let s = self else { return }
            if let e = s.shownEntry { s.showOne(e, gen: s.generation) } else { s.render() }
        }
        photoInfo = pi
    }

    /// Where the sections are drawn.
    private var display: NSTextView { return photoInfo?.textView ?? textView }

    /// 0.16: glass on or off.
    func applyFinish() {
        let tm = ThemeManager.shared
        if glass == nil { glass = GlassBacking(in: view) }
        glass?.apply(base: tm.sidebar, leftLine: tm.separator)
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        view.fillColor = tm.sidebar
        view.leftLine = tm.separator
        if glass == nil { glass = GlassBacking(in: view) }
        glass?.apply(base: tm.sidebar, leftLine: tm.separator)
        textView.linkTextAttributes = [.foregroundColor: tm.accent, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .cursor: NSCursor.pointingHand]
        copyButton.applyTheme("Copy Info")
        exifButton.applyTheme("All Metadata (ExifTool)")
        photoInfo?.textView.linkTextAttributes = textView.linkTextAttributes
        photoInfo?.applyTheme()
        render()
    }

    // MARK: Showing a selection

    /// Called on every selection change while the inspector is visible.
    /// `folder` is shown when nothing is selected.
    func show(entries: [FileEntry], folder: String) {
        pending?.cancel()
        generation += 1
        let gen = generation
        // Wait for the selection to settle so arrowing through a folder doesn't read every file.
        let item = DispatchWorkItem { [weak self] in self?.load(entries: entries, folder: folder, gen: gen) }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    /// Hidden: stop any work and forget the content.
    func clear() {
        pending?.cancel()
        generation += 1
        templateShown = false
        photoInfo?.clearInfo()
        sizeLink = nil
        sizeJob = nil
        sections = []
        image = nil
        shownPath = nil
        shownEntry = nil
        render()
    }

    private func load(entries: [FileEntry], folder: String, gen: Int) {
        guard gen == generation else { return }
        templateShown = false
        if entries.count > 1 {
            showMany(entries)
            return
        }
        if let e = entries.first {
            showOne(e, gen: gen)
            return
        }
        // Nothing selected: describe the folder being shown. alpha.82 (user: the combo window, whose inspector
        // is always shown, got slower and slower on a busy share): the folder is looked up off the main thread.
        let flag = latest
        work.async { [weak self] in
            if flag.value != gen { return }
            var err: Int32 = 0
            let e = FileEntry.make(path: folder, err: &err)
            DispatchQueue.main.async {
                guard let s = self, s.generation == gen else { return }
                if let e = e {
                    s.showOne(e, gen: gen)
                } else {
                    s.sections = [MetaSection("Folder", [("Path", folder), ("Can't read", "\(Sys.errorText(err)) (code \(err))")])]
                    s.image = nil
                    s.render()
                }
            }
        }
    }

    private func showMany(_ entries: [FileEntry]) {
        shownPath = nil
        shownEntry = nil
        var s = MetaSection("Selection")
        let folders = entries.filter { $0.kind == .directory }.count
        let files = entries.count - folders
        s.add("Items", "\(entries.count) (\(files) file\(files == 1 ? "" : "s"), \(folders) folder\(folders == 1 ? "" : "s"))")
        let bytes = entries.filter { $0.size > 0 && $0.kind != .directory }.reduce(Int64(0)) { $0 + $1.size }
        s.add("Size", Listing.sizeText(bytes) + (folders > 0 ? " + folders (not counted)" : ""))
        var kinds: [String: Int] = [:]
        for e in entries { kinds[PhotoFormats.family(e.name) ?? KindCache.shared.kind(e), default: 0] += 1 }
        for (k, n) in kinds.sorted(by: { $0.value > $1.value }).prefix(8) { s.add(k, "\(n)") }
        let photos = entries.filter { PhotoFormats.isImage($0.name) }.count
        if photos > 0 { s.add("Photos", "\(photos) (Space shows them in Quick Look)") }
        sections = [s]
        image = IconCache.shared.largeIcon(forMany: entries)
        // alpha.72 / alpha.81: the folders in the selection are counted on "Calculate" only.
        let dirs = entries.filter { $0.kind == .directory }.map { $0.path }
        sizeJob = dirs.isEmpty || !countsFolderSizes ? nil : (dirs, bytes, files, false)
        sizeLink = sizeJob == nil ? nil : "Calculate"
        render()
    }

    /// alpha.81: "Calculate" / "Count again" clicked in the Size row.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard (link as? String) == InspectorController.sizeURL || (link as? URL)?.absoluteString == InspectorController.sizeURL,
            let job = sizeJob else { return false }
        countSizes(job)
        return true
    }

    /// Counts the folders (background, stopped by a new selection), only on their own drive (FolderSize).
    private func countSizes(_ job: (dirs: [String], bytes: Int64, files: Int, single: Bool)) {
        guard !sections.isEmpty, let i = sections[0].rows.firstIndex(where: { $0.0 == "Size" }) else { return }
        sizeLink = nil
        sections[0].rows[i] = ("Size", InspectorController.pending)
        render()
        let gen = generation, flag = latest
        let started = Date()
        work.async { [weak self] in
            var total = job.bytes, nFiles = job.files, nFolders = 0, unread = 0
            for d in job.dirs {
                let r = FolderSize.compute(d, isCancelled: { flag.value != gen })
                if r.cancelled { return }
                total += r.bytes; nFiles += r.files; nFolders += r.folders; unread += r.unreadable
            }
            DispatchQueue.main.async {
                guard let s = self, s.generation == gen, !s.sections.isEmpty,
                    let i = s.sections[0].rows.firstIndex(where: { $0.0 == "Size" }) else { return }
                var t = "\(Listing.sizeText(total)) for \(nFiles) file\(nFiles == 1 ? "" : "s")"
                if job.single { t += " in \(nFolders) folder\(nFolders == 1 ? "" : "s")" }
                if unread > 0 { t += " (\(unread) could not be read)" }
                if job.single, let p = job.dirs.first {
                    let f = DateFormatter()
                    f.timeStyle = .short
                    f.dateStyle = .none
                    t += " - counted \(f.string(from: started))"
                    InspectorController.sizeMemo[p] = t
                }
                s.sections[0].rows[i] = ("Size", t)
                s.sizeLink = "Count again"
                s.render()
            }
        }
    }

    private func showOne(_ e: FileEntry, gen: Int) {
        shownPath = e.path
        shownEntry = e
        sections = [InspectorController.generalSection(e)]
        sizeLink = nil
        sizeJob = nil
        if countsFolderSizes && e.kind == .directory && !sections.isEmpty {
            // alpha.81: counted on "Calculate" only; a count made earlier this session is shown with its time.
            let memo = InspectorController.sizeMemo[e.path]
            let row = ("Size", memo ?? "Not counted")
            if let i = sections[0].rows.firstIndex(where: { $0.0 == "Size" }) { sections[0].rows[i] = row }
            else { sections[0].rows.insert(row, at: min(3, sections[0].rows.count)) }
            sizeJob = ([e.path], 0, 0, true)
            sizeLink = memo == nil ? "Calculate" : "Count again"
        }
        image = InspectorController.thumbCache.object(forKey: NSString(string: thumbKey(e))) ?? IconCache.shared.largeIcon(for: e)
        // alpha.95: a picture in the combo window - its File Info (read by PhotoInfoStore, only what the preset
        // needs); the sections' reads are skipped.
        templateShown = false
        if let pi = photoInfo, !pi.showsDetails, e.kind == .file, PhotoFormats.isImage(e.name) {
            templateShown = true
            pi.show(e, settle: false)          // the inspector has already waited for the selection to rest
        }
        render()

        let wantsThumb = e.kind == .file && InspectorController.thumbCache.object(forKey: NSString(string: thumbKey(e))) == nil
        let path = e.path
        let flag = latest
        let template = templateShown
        work.async { [weak self] in
            if flag.value != gen { return }
            if !template {
                let d = InspectorController.details(for: e, stillWanted: { flag.value == gen })
                DispatchQueue.main.async {
                    guard let s = self, s.generation == gen, s.shownPath == path else { return }
                    if !s.sections.isEmpty { s.sections[0].rows += d.general }
                    s.sections += d.sections
                    s.render()
                }
            }
            if wantsThumb && flag.value == gen {
                let img = ImageMeta.thumbnail(path: path, maxPixels: 512)
                DispatchQueue.main.async {
                    guard let s = self, let cg = img else { return }
                    let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    InspectorController.thumbCache.setObject(ns, forKey: NSString(string: s.thumbKey(e)))
                    if s.generation == gen && s.shownPath == path {
                        s.image = ns
                        s.render()
                    }
                }
            }
        }
    }

    /// Everything that needs disk reads beyond lstat: extra general rows (Added, Owner, Tags) and the
    /// photo sections (embedded metadata, ExifTool fallback, sidecar). Blocking: call off the main thread.
    static func details(for e: FileEntry, stillWanted: () -> Bool = { return true }) -> (general: [(String, String)], sections: [MetaSection]) {
        let path = e.path
        // 1.0.0-alpha.134 Elvis: the asset's Elvis metadata (read-only), grouped by Elvis's field categories.
        if ElvisCatalog.isElvis(path) { return ([], ElvisCatalog.shared.details(path)) }
        var general: [(String, String)] = []
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let owner = [attrs?[.ownerAccountName] as? String, attrs?[.groupOwnerAccountName] as? String].compactMap { $0 }
        let added = e.added > 0 ? 0 : DateAdded.get(path)
        if added > 0 { general.append(("Added", dateFormatter.string(from: Date(timeIntervalSince1970: added)))) }
        if !owner.isEmpty { general.append(("Owner", owner.joined(separator: " / "))) }
        let tags = App.ops.tagNames(path)
        if !tags.isEmpty { general.append(("Tags", tags.joined(separator: ", "))) }

        let isImage = PhotoFormats.isImage(e.name) && e.kind != .directory
        guard isImage else { return (general, []) }
        var extra: [MetaSection]
        if let c = metaCache.get(path, size: e.size, modified: e.modified) {
            extra = c
        } else {
            extra = ImageMeta.read(path: path)
            var cacheIt = true
            // macOS couldn't read it (e.g. a newer RAW format on High Sierra): ask ExifTool.
            let unreadable = !extra.contains { $0.title == "Camera" || $0.rows.contains { $0.0 == "Dimensions" } }
            let rawWithoutCamera = PhotoFormats.isRaw(path) && !extra.contains { $0.title == "Camera" }
            if (unreadable || rawWithoutCamera) && ExifTool.command != nil && stillWanted() {
                let r = ExifTool.summary(of: path)
                if !r.sections.isEmpty {
                    extra = extra.filter { $0.title != "Image" || $0.rows.contains { $0.0 == "Dimensions" } } + r.sections
                } else if let err = r.error {
                    extra.append(MetaSection("ExifTool", [("Error", err)]))
                    cacheIt = false
                }
                Log.shared?.info("Inspector: macOS could not read details of \(path); ExifTool \(r.error ?? "gave \(r.sections.count) sections")")
            }
            if cacheIt { metaCache.put(path, size: e.size, modified: e.modified, extra) }
        }
        // 0.18: ONE set of metadata - the picture's own or its sidecar's, whichever file was changed last.
        let embeddedTitle = "Description (embedded IPTC / XMP)"
        if let sc = Sidecars.find(for: path) {
            var e2: Int32 = 0
            let scMod = Sys.lstatInfo(sc, &e2)?.modified ?? 0
            // PhotoLab S6: metadata dates first when both have one.
            let sd = XMPReader.read(path: sc)?.metadataDate
            let id = sd == nil ? nil : ImageMeta.metadataDate(path)
            if MetaPlan.current(imageModified: e.modified, sidecarModified: scMod, imageMetadataDate: id, sidecarMetadataDate: sd) == .sidecar {
                var s = MetaSection("Description (sidecar \(Paths.lastComponent(sc)))")
                if let f = XMPReader.read(path: sc) {
                    if let r = f.rating { s.add("Rating", MetaFormat.stars(r)) }
                    s.add("Label", f.label)
                    s.add("Title", f.title)
                    s.add("Description", f.description)
                    if !f.keywords.isEmpty { s.add("Keywords", f.keywords.joined(separator: ", ")) }
                    if !f.creator.isEmpty { s.add("Creator", f.creator.joined(separator: ", ")) }
                    s.add("Copyright", f.rights)
                    if f.isEmpty { s.add("Contents", "No rating, label or description") }
                } else {
                    s.add("Contents", "Could not be read")
                }
                s.add("Shown because", "the sidecar was changed after the picture file (\(MetaFormat.shortDate(scMod)) / \(MetaFormat.shortDate(e.modified)))")
                extra = extra.filter { $0.title != embeddedTitle } + [s]
            } else {
                if let i = extra.index(where: { $0.title == embeddedTitle }) {
                    extra[i].add("Shown because", "the picture file was changed after its sidecar \(Paths.lastComponent(sc)) (\(MetaFormat.shortDate(e.modified)) / \(MetaFormat.shortDate(scMod)))")
                }
            }
        }
        return (general, extra)
    }

    /// All sections for one item, ready for "Copy Info as Text". Blocking: call off the main thread.
    static func allSections(for e: FileEntry) -> [MetaSection] {
        var g = generalSection(e)
        let d = details(for: e)
        g.rows += d.general
        return [g] + d.sections
    }

    /// Numbered plain-ASCII lines (L0001 ...) with a closing total line, for AutoType.
    static func numberedText(_ sections: [MetaSection]) -> String {
        let lines = sections.flatMap { $0.asciiLines }
        var out: [String] = []
        for (i, l) in lines.enumerated() { out.append(String(format: "L%04d ", i + 1) + l) }
        out.append(String(format: "L%04d END total-lines=%d", lines.count + 1, lines.count + 1))
        return out.joined(separator: "\n")
    }

    private func thumbKey(_ e: FileEntry) -> String {
        return "\(e.path)|\(e.size)|\(e.modified)"
    }

    static func generalSection(_ e: FileEntry) -> MetaSection {
        var s = MetaSection(e.kind == .directory ? "Folder" : "File")
        s.add("Name", e.name)
        if e.kind != .directory { s.add("Extension", e.ext.isEmpty ? "(none)" : e.ext) }
        s.add("Kind", PhotoFormats.family(e.name).map { "\($0), \(KindCache.shared.kind(e))" } ?? KindCache.shared.kind(e))
        if e.size >= 0 { s.add("Size", "\(Listing.sizeText(e.size)) (\(e.size) bytes)") }
        s.add("Where", Paths.parent(e.path))
        s.add("Full path", e.path)
        s.add("Created", dateText(e.created))
        s.add("Modified", dateText(e.modified))
        if e.added > 0 { s.add("Added", dateText(e.added)) }
        s.add("Permissions", "\(permissionString(e.permissions)) (\(String(e.permissions, radix: 8)))")
        if e.kind == .symlink { s.add("Points to", Sys.readLink(e.path) ?? "(unreadable)") }
        if e.isHidden { s.add("Hidden", "Yes") }
        return s
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    static func dateText(_ t: Double) -> String {
        if t <= 0 { return "--" }
        return InspectorController.dateFormatter.string(from: Date(timeIntervalSince1970: t))
    }

    // MARK: Drawing

    private func render() {
        let tm = ThemeManager.shared
        imageView.image = image
        exifButton.isEnabled = ExifTool.path != nil && shownEntry.map { $0.kind == .file } == true
        exifButton.toolTip = ExifTool.path == nil
            ? "ExifTool is not available (it is normally bundled inside PhotoLab.app)."
            : "List every tag ExifTool can read (read-only)"
        if templateShown {                  // alpha.95: the File Info text draws itself
            placeSizeSpinner("")
            return
        }
        let out = NSMutableAttributedString(string: "")
        let para = NSMutableParagraphStyle()
        let labelWidth: CGFloat = 96
        para.tabStops = [NSTextTab(textAlignment: .left, location: labelWidth, options: [:])]
        para.headIndent = labelWidth
        para.paragraphSpacing = 2
        let titlePara = NSMutableParagraphStyle()
        titlePara.paragraphSpacingBefore = 8
        titlePara.paragraphSpacing = 3
        if sections.isEmpty {
            out.append(NSAttributedString(string: "Nothing to show", attributes: [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.secondaryText]))
        }
        for sec in sections {
            // Section headings: regular weight (bold letters ran together), a size above the rows, text colour.
            out.append(NSAttributedString(string: sec.title.uppercased() + "\n",
                                          attributes: [AttrKey.font: tm.font, AttrKey.foregroundColor: tm.text, AttrKey.paragraphStyle: titlePara]))
            for (k, v) in sec.rows {
                out.append(NSAttributedString(string: k + "\t", attributes: [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.secondaryText, AttrKey.paragraphStyle: para]))
                if k == "Size", let link = sizeLink, sec.title == sections.first?.title {
                    out.append(NSAttributedString(string: v + "  ", attributes: [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.text, AttrKey.paragraphStyle: para]))
                    out.append(NSAttributedString(string: link, attributes: [AttrKey.font: tm.smallFont, AttrKey.paragraphStyle: para,
                                                                             AttrKey.link: InspectorController.sizeURL]))
                    out.append(NSAttributedString(string: "\n", attributes: [AttrKey.font: tm.smallFont, AttrKey.paragraphStyle: para]))
                    continue
                }
                out.append(NSAttributedString(string: v + "\n", attributes: [AttrKey.font: tm.smallFont, AttrKey.foregroundColor: tm.text, AttrKey.paragraphStyle: para]))
            }
        }
        if let pi = photoInfo {
            if pi.entry != nil { pi.clearInfo() }      // no File Info still on its way over the sections
            pi.setDetails(out)
        } else {
            textView.textStorage?.setAttributedString(out)
            textView.scroll(NSPoint.zero)
        }
        placeSizeSpinner(out.string)
    }

    /// The spinner sits over the placeholder in the Size row; gone when there is none.
    private func placeSizeSpinner(_ text: String) {
        let textView = display
        let r = (text as NSString).range(of: InspectorController.pending)
        guard r.location != NSNotFound, let lm = textView.layoutManager, let tc = textView.textContainer else {
            sizeSpinner.stopAnimation(nil)
            sizeSpinner.removeFromSuperview()
            return
        }
        lm.ensureLayout(for: tc)
        let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: g, in: tc)
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        if sizeSpinner.superview !== textView { textView.addSubview(sizeSpinner) }
        sizeSpinner.setFrameOrigin(NSPoint(x: rect.minX + 1, y: rect.minY + max(0, (rect.height - 14) / 2)))
        sizeSpinner.startAnimation(nil)
    }

    // MARK: Buttons

    @objc func copyInfo(_ sender: Any?) {
        if templateShown, let pi = photoInfo {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(pi.plainText, forType: .string)
        } else {
            if sections.isEmpty { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(InspectorController.numberedText(sections), forType: .string)
        }
        copyButton.applyTheme("Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.copyButton.applyTheme("Copy Info") }
    }

    @objc func runExifTool(_ sender: Any?) {
        guard let e = shownEntry, e.kind == .file else { return }
        let gen = generation
        let path = e.path
        if templateShown {                  // alpha.95: the sections take the File Info's place for this picture
            templateShown = false
            photoInfo?.clearInfo()
        }
        var waiting = MetaSection("ExifTool (all metadata)")
        waiting.add("Status", "Reading\u{2026}")
        sections = sections.filter { $0.title != waiting.title } + [waiting]
        render()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = ExifTool.allMetadata(of: path)
            DispatchQueue.main.async {
                guard let s = self, s.generation == gen, s.shownPath == path else { return }
                var sec = MetaSection("ExifTool (all metadata)")
                if let err = r.error {
                    sec.add("Error", err)
                } else {
                    for line in r.lines {
                        // "[EXIF]          Make                : NIKON CORPORATION"
                        if let colon = line.range(of: " : ") {
                            let key = line[..<colon.lowerBound].split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
                            sec.add(key, String(line[colon.upperBound...]))
                        } else {
                            sec.add("-", line)
                        }
                    }
                }
                s.sections = s.sections.filter { $0.title != sec.title } + [sec]
                s.render()
                Log.shared?.info("Inspector: ExifTool read \(path): \(r.error ?? "\(r.lines.count) lines")")
            }
        }
    }
}

/// Inspector background with a 1-point line on its left edge.
final class InspectorPane: FillView {
    var leftLine: NSColor? = nil {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let c = leftLine {
            c.setFill()
            NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        }
    }
}
