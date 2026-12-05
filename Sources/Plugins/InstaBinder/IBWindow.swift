// IBWindow.swift - InstaBinder's window (docs/INSTABINDER.md section 2): binders as tabs; the page grid on
// the left; the tools on the right with Outs under them. Every change can be undone; each binder saves
// itself (its .instabinder working file, through PhotoLab) a moment after every change.

import AppKit

final class IBFlippedView: NSView {
    override var isFlipped: Bool { return true }
}

/// One open binder.
final class IBDoc {
    let id = ibNewID()
    var name = ""
    var settings: IBSettings
    var state = IBState()
    var savePath: String?
    let undo = UndoManager()
    var dirty = false
    var saving = false
    var saveAgain = false
    var saveTimer: Timer?
    var lastError = ""
    var exportName = ""                  // File Name ("" = asked when exporting)
    var exportFolder = ""                // Export Location ("" = asked when exporting)

    init(settings: IBSettings) { self.settings = settings }

    var title: String {
        if !name.isEmpty { return name }
        return state.pages.isEmpty && state.outs.isEmpty ? "New Binder" : "Untitled Binder"
    }

    /// The folder the working file goes to before an export location is set: the first page's picture's.
    var homeFolder: String? {
        if !exportFolder.isEmpty { return exportFolder }
        guard let img = (state.pages + state.outs).lazy.flatMap({ $0.images }).first else { return nil }
        return IBNames.folder(img)
    }

    var defaultName: String {
        let all = state.pages.flatMap { $0.images } + state.outs.flatMap { $0.images }
        guard let first = all.first else { return "Binder" }
        let c = IBNames.commonName(all.prefix(200).map { IBNames.base($0) })
        return IBNames.safeFileName(c.isEmpty ? IBNames.jobName(IBNames.base(first)) : c)
    }
}

final class IBWindowController: NSObject, NSWindowDelegate, IBGridHost, NSTextViewDelegate, NSMenuDelegate {
    static let shared = IBWindowController()

    private var window: NSWindow!
    private var docs: [IBDoc] = []
    private var current = 0
    private var doc: IBDoc { return docs[current] }

    private let mainGrid = IBGridView(list: .main)
    private let outsGrid = IBGridView(list: .outs)
    private weak var activeGrid: IBGridView?
    private let tabs = NSSegmentedControl(labels: ["New Binder"], trackingMode: .selectOne, target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")
    private let indesignLabel = NSTextField(labelWithString: "Looking for InDesign\u{2026}")
    private let thumbSlider = NSSlider(value: 320, minValue: 160, maxValue: 640, target: nil, action: nil)
    private let outsSlider = NSSlider(value: 160, minValue: 80, maxValue: 320, target: nil, action: nil)

    // Tools
    private var globalText: NSTextView!
    private var overrideText: NSTextView!
    private var customText: NSTextView!
    private weak var lastText: NSTextView?
    private let variables = NSPopUpButton(frame: .zero, pullsDown: true)
    private let fontPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sizeField = NSTextField(string: "12")
    private let stylePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let pageLabel = NSTextField(labelWithString: "No page selected")
    private let overrideCheck = NSButton(checkboxWithTitle: "Override global caption", target: nil, action: nil)
    private let newLineCheck = NSButton(checkboxWithTitle: "On new line", target: nil, action: nil)
    private let alignPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let customStylePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let gapField = NSTextField(string: "")
    private let marginField = NSTextField(string: "")
    private let captionField = NSTextField(string: "")
    private let holeCheck = NSButton(checkboxWithTitle: "Leave space for hole punch (1/2 in, top edge)", target: nil, action: nil)
    private let rotateCheck = NSButton(checkboxWithTitle: "Rotate verticals (turned, caption along the left edge)", target: nil, action: nil)
    private let singleFitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let multiFitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let presets = NSPopUpButton(frame: .zero, pullsDown: true)
    // Export (release 2)
    private let pdfPresetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let viewPresetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let inddCheck = NSButton(checkboxWithTitle: "Indd", target: nil, action: nil)
    private let idmlCheck = NSButton(checkboxWithTitle: "IDML", target: nil, action: nil)
    private let pdfCheck = NSButton(checkboxWithTitle: "PDF", target: nil, action: nil)
    private let viewCheck = NSButton(checkboxWithTitle: "View PDF", target: nil, action: nil)
    private let nameField = NSTextField(string: "")
    private let folderLabel = NSTextField(labelWithString: "Asked when exporting")
    private let exportStatus = NSTextField(wrappingLabelWithString: "")
    private let indesignPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var exportButtons: [NSButton] = []
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private var indesignCopies: [IBInDesign.Copy] = []
    private var exporting = false
    private let stopFlag = PluginAtomicInt()
    private let shelf = IBLayoutShelf(frame: NSRect(x: 0, y: 0, width: 340, height: 150))

    private var renderCache: [String: String] = [:]
    private var renderPending: [String: (path: String, text: String, seq: Int)] = [:]
    private var renderScheduled = false
    private var editRegistered = false
    private var redrawScheduled = false
    private var fontsReady = false
    private var watched = Set<String>()
    private var watchScheduled = false
    private let saveQueue = DispatchQueue(label: "instabinder.save")

    var binderID: String { return doc.id }
    var settings: IBSettings { return doc.settings }
    var turns: [String: Int] { return docs.isEmpty ? [:] : doc.state.turns }

    // MARK: Showing

    func show() {
        if window == nil { build() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func build() {
        IBStore.shared.load()
        IBLayoutLibrary.shared.reload()
        docs = [IBDoc(settings: IBStore.shared.defaults)]
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 880), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "InstaBinder"
        w.minSize = NSSize(width: 900, height: 560)
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w
        let content = w.contentView!
        let W = content.bounds.width, H = content.bounds.height

        // Top bar: binders as tabs
        let top = NSView(frame: NSRect(x: 0, y: H - 40, width: W, height: 40))
        top.autoresizingMask = [.width, .minYMargin]
        tabs.target = self
        tabs.action = #selector(tabChosen(_:))
        tabs.frame = NSRect(x: 12, y: 8, width: W - 420, height: 24)
        tabs.autoresizingMask = [.width]
        top.addSubview(tabs)
        var x = W - 400
        for (t, a) in [("New Binder", #selector(newBinder(_:))), ("Open Binder\u{2026}", #selector(openBinder(_:))), ("Close Binder", #selector(closeBinder(_:)))] {
            let b = NSButton(title: t, target: self, action: a)
            b.bezelStyle = .rounded
            b.frame = NSRect(x: x, y: 4, width: 128, height: 32)
            b.autoresizingMask = [.minXMargin]
            top.addSubview(b)
            x += 130
        }
        content.addSubview(top)

        // Status bar
        let status = NSView(frame: NSRect(x: 0, y: 0, width: W, height: 30))
        status.autoresizingMask = [.width, .maxYMargin]
        statusLabel.frame = NSRect(x: 12, y: 7, width: 520, height: 16)
        statusLabel.autoresizingMask = [.width]
        statusLabel.lineBreakMode = .byTruncatingTail
        indesignLabel.frame = NSRect(x: W - 620, y: 7, width: 380, height: 16)
        indesignLabel.autoresizingMask = [.minXMargin]
        indesignLabel.alignment = .right
        indesignLabel.textColor = .secondaryLabelColor
        indesignLabel.lineBreakMode = .byTruncatingTail
        let pagesSize = NSTextField(labelWithString: "Page size")
        pagesSize.frame = NSRect(x: W - 225, y: 7, width: 70, height: 16)
        pagesSize.autoresizingMask = [.minXMargin]
        pagesSize.textColor = .secondaryLabelColor
        thumbSlider.frame = NSRect(x: W - 150, y: 5, width: 136, height: 20)
        thumbSlider.autoresizingMask = [.minXMargin]
        thumbSlider.target = self
        thumbSlider.action = #selector(thumbChanged(_:))
        thumbSlider.doubleValue = Double(IBStore.shared.thumb)
        for v in [statusLabel, indesignLabel, pagesSize, thumbSlider] as [NSView] { status.addSubview(v) }
        content.addSubview(status)

        // The page grid | tools over Outs
        let split = NSSplitView(frame: NSRect(x: 0, y: 30, width: W, height: H - 70))
        split.isVertical = true
        split.dividerStyle = .thin
        split.autoresizingMask = [.width, .height]
        let mainScroll = scroll(for: mainGrid)
        mainGrid.cellWidth = IBStore.shared.thumb
        mainGrid.placeholder = "Drop pictures or folders here (from PhotoLab or the Finder), or an .instabinder file to open it"
        let right = NSSplitView(frame: NSRect(x: 0, y: 0, width: 380, height: H - 70))
        right.isVertical = false
        right.dividerStyle = .thin
        let toolsScroll = buildTools()
        let outsBox = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 280))
        let outsTitle = NSTextField(labelWithString: "Outs \u{2014} not part of the binder, never exported")
        outsTitle.font = NSFont.boldSystemFont(ofSize: 12)
        outsTitle.frame = NSRect(x: 10, y: 280 - 24, width: 250, height: 18)
        outsTitle.autoresizingMask = [.minYMargin, .width]
        outsSlider.frame = NSRect(x: 380 - 110, y: 280 - 24, width: 100, height: 18)
        outsSlider.autoresizingMask = [.minYMargin, .minXMargin]
        outsSlider.target = self
        outsSlider.action = #selector(outsThumbChanged(_:))
        outsSlider.doubleValue = Double(IBStore.shared.outsThumb)
        let outsScroll = scroll(for: outsGrid)
        outsScroll.frame = NSRect(x: 0, y: 0, width: 380, height: 280 - 30)
        outsScroll.autoresizingMask = [.width, .height]
        outsGrid.cellWidth = IBStore.shared.outsThumb
        outsGrid.placeholder = "Drag pages here to leave them out"
        outsBox.addSubview(outsTitle)
        outsBox.addSubview(outsSlider)
        outsBox.addSubview(outsScroll)
        right.addSubview(toolsScroll)
        right.addSubview(outsBox)
        split.addSubview(mainScroll)
        split.addSubview(right)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 250), forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 260), forSubviewAt: 1)
        right.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 250), forSubviewAt: 0)
        right.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 260), forSubviewAt: 1)
        content.addSubview(split)
        split.adjustSubviews()
        split.setPosition(W - 390, ofDividerAt: 0)
        right.adjustSubviews()
        right.setPosition((H - 70) * 0.64, ofDividerAt: 0)

        mainGrid.host = self
        outsGrid.host = self
        activeGrid = mainGrid
        w.setFrameAutosaveName("InstaBinderWindow")
        if !w.setFrameUsingName("InstaBinderWindow") { w.center() }

        IBPictures.shared.onLoaded = { [weak self] _ in self?.scheduleRedraw() }
        PluginKit.shared.onNotice = { [weak self] method, params in
            if method == "files.changed" { self?.filesChanged(params["files"] as? [String] ?? [], checked: false) }
        }
        let binderMenu = NSMenu(title: "Binder")
        let check = NSMenuItem(title: "Check Links", action: #selector(checkLinks(_:)), keyEquivalent: "r")
        check.target = self
        binderMenu.addItem(check)
        let bm = NSMenuItem(title: "Binder", action: nil, keyEquivalent: "")
        bm.submenu = binderMenu
        NSApp.mainMenu?.addItem(bm)
        NotificationCenter.default.addObserver(self, selector: #selector(willTerminate(_:)), name: NSApplication.willTerminateNotification, object: nil)
        refreshAll()
        startBackgroundWork()
    }

    private func scroll(for grid: IBGridView) -> NSScrollView {
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = true
        sv.backgroundColor = PluginKit.shared.color("background", NSColor(white: 0.18, alpha: 1))
        sv.documentView = grid
        grid.frame = NSRect(x: 0, y: 0, width: sv.contentSize.width, height: sv.contentSize.height)
        return sv
    }

    /// Fonts, the Variables menu and InDesign: looked up once, off the main thread.
    private func startBackgroundWork() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            IBFonts.registerAdobeFonts()
            DispatchQueue.main.async {
                IBFonts.forget()
                self?.fontsReady = true
                self?.fillFonts()
                self?.scheduleRedraw()
            }
            let copies = IBInDesign.installed()
            let text = IBInDesign.summary(copies)
            DispatchQueue.main.async {
                self?.indesignLabel.stringValue = text
                self?.indesignLabel.textColor = copies.isEmpty ? NSColor.systemOrange : .secondaryLabelColor
                self?.indesignCopies = copies
                self?.fillInDesign()
            }
            let groups = PluginKit.shared.callAndWait("host.template.menu", [:], timeout: 10).result?["groups"] as? [[String: Any]] ?? []
            DispatchQueue.main.async { self?.fillVariables(groups) }
        }
    }

    // MARK: The tools pane

    private func label(_ s: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? NSFont.boldSystemFont(ofSize: 12) : NSFont.systemFont(ofSize: 11)
        if !bold { l.textColor = .secondaryLabelColor }
        return l
    }

    private func textBox(_ height: CGFloat) -> (NSScrollView, NSTextView) {
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: height))
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: height))
        tv.minSize = NSSize(width: 0, height: height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.font = NSFont.systemFont(ofSize: 12)
        tv.delegate = self
        sv.documentView = tv
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.heightAnchor.constraint(equalToConstant: height).isActive = true
        return (sv, tv)
    }

    private func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.alignment = .centerY
        r.spacing = spacing
        return r
    }

    private func inchField(_ f: NSTextField) -> NSTextField {
        f.target = self
        f.action = #selector(layoutFieldChanged(_:))
        f.alignment = .right
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: 64).isActive = true
        f.cell?.sendsActionOnEndEditing = true
        return f
    }

    private func buildTools() -> NSScrollView {
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 500))
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = false
        let docView = IBFlippedView(frame: NSRect(x: 0, y: 0, width: 380, height: 900))
        docView.translatesAutoresizingMaskIntoConstraints = false
        sv.documentView = docView
        let clip = sv.contentView
        NSLayoutConstraint.activate([
            docView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            docView.topAnchor.constraint(equalTo: clip.topAnchor),
        ])

        let (gsv, gtv) = textBox(64)
        globalText = gtv
        let (osv, otv) = textBox(44)
        overrideText = otv
        let (csv, ctv) = textBox(44)
        customText = ctv

        variables.addItem(withTitle: "Variables")
        variables.toolTip = "Puts a variable where the cursor is in the caption being edited. {filename} on a page with several pictures is the part their names share, without the shots."
        fillVariables([])
        fontPopup.target = self; fontPopup.action = #selector(fontChanged(_:))
        fillFonts()
        sizeField.target = self; sizeField.action = #selector(fontChanged(_:))
        sizeField.cell?.sendsActionOnEndEditing = true
        sizeField.translatesAutoresizingMaskIntoConstraints = false
        sizeField.widthAnchor.constraint(equalToConstant: 44).isActive = true
        stylePopup.addItems(withTitles: IBStyle.all.map { $0.title })
        stylePopup.target = self; stylePopup.action = #selector(fontChanged(_:))
        fontPopup.translatesAutoresizingMaskIntoConstraints = false
        fontPopup.widthAnchor.constraint(equalToConstant: 160).isActive = true

        overrideCheck.target = self; overrideCheck.action = #selector(pageControlChanged(_:))
        newLineCheck.target = self; newLineCheck.action = #selector(pageControlChanged(_:))
        alignPopup.addItems(withTitles: IBAlign.all.map { $0.title })
        alignPopup.target = self; alignPopup.action = #selector(pageControlChanged(_:))
        customStylePopup.addItems(withTitles: IBStyle.all.map { $0.title })
        customStylePopup.target = self; customStylePopup.action = #selector(pageControlChanged(_:))
        fitPopup.addItems(withTitles: ["As the binder is set", "Fit (whole picture)", "Fill (cropped to the frame)"])
        fitPopup.target = self; fitPopup.action = #selector(pageControlChanged(_:))

        holeCheck.target = self; holeCheck.action = #selector(layoutFieldChanged(_:))
        rotateCheck.target = self; rotateCheck.action = #selector(layoutFieldChanged(_:))
        singleFitPopup.addItems(withTitles: ["Fit", "Fill"])
        singleFitPopup.target = self; singleFitPopup.action = #selector(layoutFieldChanged(_:))
        multiFitPopup.addItems(withTitles: ["Fill", "Fit"])
        multiFitPopup.target = self; multiFitPopup.action = #selector(layoutFieldChanged(_:))
        presets.addItem(withTitle: "Presets")
        presets.menu?.delegate = self

        pageLabel.font = NSFont.systemFont(ofSize: 11)
        pageLabel.textColor = .secondaryLabelColor
        let shelfScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 150))
        shelfScroll.hasVerticalScroller = true
        shelfScroll.autohidesScrollers = true
        shelfScroll.borderType = .bezelBorder
        shelfScroll.documentView = shelf
        shelf.frame = NSRect(x: 0, y: 0, width: shelfScroll.contentSize.width, height: 150)
        shelfScroll.translatesAutoresizingMaskIntoConstraints = false
        shelfScroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
        shelf.onImport = { [weak self] paths in self?.importLayouts(paths) }
        shelf.onDelete = { [weak self] ids in self?.deleteLayouts(ids) }
        shelf.onExport = { [weak self] ids in self?.exportLayouts(ids) }
        let sep1 = NSBox(), sep2 = NSBox(), sep3 = NSBox(), sep4 = NSBox()
        for s in [sep1, sep2, sep3, sep4] { s.boxType = .separator }
        setUpExportControls()

        let stack = NSStackView(views: [
            row([label("Global Caption", bold: true), variables]),
            gsv,
            row([fontPopup, sizeField, label("pt"), stylePopup], spacing: 6),
            sep1,
            row([label("Page", bold: true), pageLabel]),
            overrideCheck,
            osv,
            row([label("Custom Caption", bold: true), newLineCheck]),
            row([alignPopup, customStylePopup], spacing: 6),
            csv,
            row([label("Pictures"), fitPopup]),
            sep2,
            label("Spacing and Margins (inches)", bold: true),
            row([label("Gap"), inchField(gapField), label("Margins"), inchField(marginField)], spacing: 6),
            row([label("Caption space"), inchField(captionField)], spacing: 6),
            holeCheck,
            rotateCheck,
            row([label("Single pictures"), singleFitPopup, label("Several"), multiFitPopup], spacing: 6),
            sep3,
            row([presets, label("Settings of this binder: save, recall, use for new binders")]),
            label("Custom Layouts (drag one into the binder)", bold: true),
            shelfScroll,
            row([button("Crop Tool\u{2026}", #selector(openCrop(_:))), label("the selected pages (also: right-click > Crop)")]),
            sep4,
            row([label("Export", bold: true), indesignPopup]),
            row([label("PDF preset"), pdfPresetPopup], spacing: 6),
            row([label("View PDF preset"), viewPresetPopup], spacing: 6),
            row([button("View PDF Settings\u{2026}", #selector(showPresetSettings(_:))), button("Import .joboptions\u{2026}", #selector(importJobOptions(_:)))], spacing: 6),
            row([inddCheck, idmlCheck, pdfCheck, viewCheck], spacing: 10),
            exportButtons[0], exportButtons[1], exportButtons[2],
            row([label("File Name"), nameField], spacing: 6),
            row([label("Export Location"), button("Choose\u{2026}", #selector(chooseExportFolder(_:))), button("Clear", #selector(clearExportFolder(_:)))], spacing: 6),
            folderLabel,
            row([stopButton, exportStatus], spacing: 8),
            label("Custom layouts come in a later release."),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 16, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: docView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
        ])
        for v in [gsv, osv, csv, sep1, sep2, sep3, sep4, folderLabel, shelfScroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        return sv
    }

    private func fillFonts() {
        let want = doc.settings.fontFamily
        fontPopup.removeAllItems()
        var fams = fontsReady ? IBFonts.families : []
        if !fams.contains(want) { fams.insert(want, at: 0) }
        fontPopup.addItems(withTitles: fams)
        fontPopup.selectItem(withTitle: want)
        fontPopup.toolTip = IBFonts.has(want) ? nil : "\(want) is not on this Mac: the grid draws Times instead. InDesign uses \(want) if it has it."
    }

    private func fillVariables(_ groups: [[String: Any]]) {
        guard let menu = variables.menu else { return }
        menu.removeAllItems()
        menu.addItem(withTitle: "Variables", action: nil, keyEquivalent: "")
        func add(_ group: String, _ items: [(String, String)]) {
            let sub = NSMenu(title: group)
            for (t, v) in items {
                let it = NSMenuItem(title: "\(t)   \(v)", action: #selector(insertVariable(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = v
                sub.addItem(it)
            }
            let gi = NSMenuItem(title: group, action: nil, keyEquivalent: "")
            gi.submenu = sub
            menu.addItem(gi)
        }
        add("InstaBinder", [("File name (pages with several pictures: their shared part)", "{filename}"), ("Shot", "{shot}"),
                            ("Job name (the name without the shot)", "{jobname}"), ("Page number", "{page}"), ("Pages", "{pages}")])
        for g in groups {
            guard let title = g["group"] as? String else { continue }
            let items = (g["items"] as? [[String]] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
            add(title, items)
        }
    }

    @objc private func insertVariable(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        let tv = lastText ?? globalText!
        if !tv.isEditable { NSSound.beep(); return }
        window.makeFirstResponder(tv)
        tv.insertText(v, replacementRange: tv.selectedRange())
    }

    // MARK: Refreshing

    private func refreshAll() {
        refreshTabs()
        mainGrid.reload()
        outsGrid.reload()
        refreshTools()
        refreshStatus()
        IBPreview.shared.redraw()
    }

    private func refreshTabs() {
        tabs.segmentCount = docs.count
        for (i, d) in docs.enumerated() {
            tabs.setLabel(d.title, forSegment: i)
            tabs.setWidth(0, forSegment: i)
        }
        tabs.selectedSegment = current
        window.title = "InstaBinder \u{2014} " + doc.title
    }

    private func refreshStatus() {
        let d = doc
        var t = "\(d.state.pages.count) page\(d.state.pages.count == 1 ? "" : "s"), \(d.state.outs.count) in Outs"
        if !d.lastError.isEmpty { t += " \u{2014} " + d.lastError }
        else if let p = d.savePath { t += " \u{2014} " + (d.dirty || d.saving ? "saving\u{2026}" : "saved as " + IBNames.base(p)) }
        else if !d.state.pages.isEmpty || !d.state.outs.isEmpty { t += " \u{2014} saved next to its pictures in a moment" }
        statusLabel.stringValue = t
        statusLabel.textColor = d.lastError.isEmpty ? .labelColor : .systemRed
    }

    private func set(_ tv: NSTextView, _ s: String) { if tv.string != s { tv.string = s } }

    private func refreshTools() {
        let s = doc.settings
        set(globalText, s.globalCaption)
        if fontPopup.titleOfSelectedItem != s.fontFamily {
            if fontPopup.item(withTitle: s.fontFamily) == nil { fillFonts() } else { fontPopup.selectItem(withTitle: s.fontFamily) }
        }
        sizeField.stringValue = format(s.fontSize)
        stylePopup.selectItem(at: IBStyle.all.firstIndex(of: s.fontStyle) ?? 0)
        gapField.stringValue = inches(s.gap)
        marginField.stringValue = inches(s.margin)
        captionField.stringValue = inches(s.captionDepth)
        holeCheck.state = s.holePunch ? .on : .off
        rotateCheck.state = s.rotateVerticals ? .on : .off
        singleFitPopup.selectItem(at: s.singleFill ? 1 : 0)
        multiFitPopup.selectItem(at: s.multiFill ? 0 : 1)
        refreshExportTools()
        refreshPageTools()
    }

    private var selectedPages: [IBPage] {
        guard let g = activeGrid else { return [] }
        let sel = g.selection
        return g.pages.filter { sel.contains($0.id) }
    }

    private func refreshPageTools() {
        let sel = selectedPages
        let on = !sel.isEmpty
        for c in [overrideCheck, newLineCheck, alignPopup, customStylePopup, fitPopup] as [NSControl] { c.isEnabled = on }
        customText.isEditable = on
        guard let p = sel.first else {
            pageLabel.stringValue = "No page selected"
            set(overrideText, ""); set(customText, "")
            overrideText.isEditable = false
            return
        }
        pageLabel.stringValue = sel.count == 1 ? (p.images.count == 1 ? IBNames.base(p.images[0]) : "\(p.images.count) pictures") : "\(sel.count) pages (changes apply to all)"
        let gone = sel.flatMap { $0.images }.filter { IBPictures.shared.isMissing($0) }
        if let g = gone.first {
            pageLabel.stringValue = "Missing: \(IBNames.base(g)) (was in \(IBNames.base(IBNames.folder(g))))" + (gone.count > 1 ? " and \(gone.count - 1) more" : "") + " \u{2014} right-click > Relink"
        }
        overrideCheck.state = p.overrideGlobal ? .on : .off
        overrideText.isEditable = p.overrideGlobal
        set(overrideText, p.overrideGlobal ? p.global : IBCaptions.own(doc.settings.globalCaption, page: p, number: pageNumber(p), total: doc.state.pages.count))
        newLineCheck.state = p.customNewLine ? .on : .off
        alignPopup.selectItem(at: IBAlign.all.firstIndex(of: p.customAlign) ?? 0)
        customStylePopup.selectItem(at: IBStyle.all.firstIndex(of: p.customStyle) ?? 0)
        set(customText, p.custom)
        fitPopup.selectItem(at: p.fit == "fit" ? 1 : (p.fit == "fill" ? 2 : 0))
    }

    private func format(_ v: CGFloat) -> String {
        let r = (Double(v) * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    private func inches(_ pt: CGFloat) -> String {
        let v = (Double(pt) / 72 * 1000).rounded() / 1000
        return String(v)
    }

    private func pageNumber(_ p: IBPage) -> Int { return (doc.state.pages.firstIndex { $0.id == p.id } ?? -1) + 1 }

    private func scheduleRedraw() {
        if redrawScheduled { return }
        redrawScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let s = self else { return }
            s.redrawScheduled = false
            s.mainGrid.needsDisplay = true
            s.outsGrid.needsDisplay = true
            IBPreview.shared.redraw()
            IBCropTool.shared.redraw()
        }
    }

    // MARK: Changes and Undo

    private typealias Snapshot = (state: IBState, settings: IBSettings)

    private func registerUndo(_ d: IBDoc, _ before: Snapshot, _ name: String) {
        d.undo.registerUndo(withTarget: self) { me in
            let now: Snapshot = (d.state, d.settings)
            d.state = before.state
            d.settings = before.settings
            me.registerUndo(d, now, name)
            me.changed(d, tools: true)
        }
        d.undo.setActionName(name)
    }

    /// A change to the binder, undoable as one step.
    private func change(_ name: String, tools: Bool = true, _ f: (IBDoc) -> Void) {
        let d = doc
        let before: Snapshot = (d.state, d.settings)
        f(d)
        if d.state == before.state && d.settings == before.settings { return }
        registerUndo(d, before, name)
        changed(d, tools: tools)
    }

    private func changed(_ d: IBDoc, tools: Bool) {
        d.lastError = ""
        if d === doc {
            mainGrid.reload()
            outsGrid.reload()
            if tools { refreshTools() }
            IBPreview.shared.redraw()
        }
        scheduleSave(d)
        refreshTabs()
        refreshStatus()
        scheduleWatch()
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { return docs.isEmpty ? nil : doc.undo }

    @objc func undo(_ sender: Any?) { if doc.undo.canUndo { doc.undo.undo() } }
    @objc func redo(_ sender: Any?) { if doc.undo.canRedo { doc.undo.redo() } }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(undo(_:)) { item.title = doc.undo.undoMenuItemTitle; return doc.undo.canUndo }
        if item.action == #selector(redo(_:)) { item.title = doc.undo.redoMenuItemTitle; return doc.undo.canRedo }
        return true
    }

    // MARK: Tools actions

    @objc private func fontChanged(_ sender: Any?) {
        let fam = fontPopup.titleOfSelectedItem ?? doc.settings.fontFamily
        let size = CGFloat(Double(sizeField.stringValue.replacingOccurrences(of: ",", with: ".")) ?? Double(doc.settings.fontSize))
        let style = IBStyle.all[max(0, stylePopup.indexOfSelectedItem)]
        change("Change Caption Font") { d in
            d.settings.fontFamily = fam
            d.settings.fontSize = min(72, max(4, size))
            d.settings.fontStyle = style
        }
    }

    @objc private func layoutFieldChanged(_ sender: Any?) {
        func pt(_ f: NSTextField, _ old: CGFloat) -> CGFloat {
            guard let v = Double(f.stringValue.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "\"", with: "")), v >= 0, v <= 2 else { return old }
            return CGFloat(v * 72)
        }
        let s = doc.settings
        let gap = pt(gapField, s.gap), margin = pt(marginField, s.margin), cap = pt(captionField, s.captionDepth)
        change("Change Layout") { d in
            d.settings.gap = gap
            d.settings.margin = margin
            d.settings.captionDepth = cap
            d.settings.holePunch = holeCheck.state == .on
            d.settings.rotateVerticals = rotateCheck.state == .on
            d.settings.singleFill = singleFitPopup.indexOfSelectedItem == 1
            d.settings.multiFill = multiFitPopup.indexOfSelectedItem == 0
        }
        refreshTools()
    }

    private func editSelected(_ name: String, tools: Bool = true, _ f: @escaping (inout IBPage) -> Void) {
        let ids = selectedPages.map { $0.id }
        if ids.isEmpty { return }
        change(name, tools: tools) { d in for id in ids { d.state.update(id, f) } }
    }

    @objc private func pageControlChanged(_ sender: Any?) {
        let ov = overrideCheck.state == .on, nl = newLineCheck.state == .on
        let al = IBAlign.all[max(0, alignPopup.indexOfSelectedItem)], st = IBStyle.all[max(0, customStylePopup.indexOfSelectedItem)]
        let fit = fitPopup.indexOfSelectedItem == 1 ? "fit" : (fitPopup.indexOfSelectedItem == 2 ? "fill" : "")
        let global = doc.settings.globalCaption
        let sel = selectedPages
        let n = doc.state.pages.count
        let numbers = Dictionary(uniqueKeysWithValues: sel.map { ($0.id, pageNumber($0)) })
        change("Change Page") { d in
            for p in sel {
                d.state.update(p.id) { q in
                    if ov && !q.overrideGlobal && q.global.isEmpty { q.global = IBCaptions.own(global, page: q, number: numbers[q.id] ?? 0, total: n) }
                    q.overrideGlobal = ov
                    q.customNewLine = nl
                    q.customAlign = al
                    q.customStyle = st
                    q.fit = fit
                }
            }
        }
        refreshPageTools()
    }

    // NSTextViewDelegate: captions are applied as they are typed (one Undo step per editing).
    func textDidBeginEditing(_ notification: Notification) {
        editRegistered = false
        if let tv = notification.object as? NSTextView { lastText = tv }
    }

    func textDidEndEditing(_ notification: Notification) { editRegistered = false }

    func textDidChange(_ notification: Notification) {
        guard let tv = notification.object as? NSTextView else { return }
        lastText = tv
        let d = doc
        let before: Snapshot = (d.state, d.settings)
        let text = tv.string
        if tv === globalText {
            d.settings.globalCaption = text
        } else {
            let ids = selectedPages.map { $0.id }
            if ids.isEmpty { return }
            for id in ids {
                d.state.update(id) { p in
                    if tv === self.customText { p.custom = text } else if p.overrideGlobal { p.global = text }
                }
            }
        }
        if d.state == before.state && d.settings == before.settings { return }
        if !editRegistered { registerUndo(d, before, tv === globalText ? "Edit Global Caption" : "Edit Caption"); editRegistered = true }
        changed(d, tools: false)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if let tv = notification.object as? NSTextView, tv === globalText || tv === overrideText || tv === customText { lastText = tv }
    }

    @objc private func thumbChanged(_ sender: NSSlider) {
        IBStore.shared.thumb = CGFloat(sender.doubleValue)
        mainGrid.cellWidth = IBStore.shared.thumb
        IBStore.shared.saveSettings()
    }

    @objc private func outsThumbChanged(_ sender: NSSlider) {
        IBStore.shared.outsThumb = CGFloat(sender.doubleValue)
        outsGrid.cellWidth = IBStore.shared.outsThumb
        IBStore.shared.saveSettings()
    }

    // MARK: Presets

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === presets.menu else { return }
        menu.removeAllItems()
        menu.addItem(withTitle: "Presets", action: nil, keyEquivalent: "")
        let store = IBStore.shared
        for n in store.presetNames {
            let it = NSMenuItem(title: n, action: #selector(applyPreset(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = n
            menu.addItem(it)
        }
        if !store.presetNames.isEmpty { menu.addItem(NSMenuItem.separator()) }
        let save = NSMenuItem(title: "Save These Settings as a Preset\u{2026}", action: #selector(savePreset(_:)), keyEquivalent: "")
        save.target = self
        menu.addItem(save)
        let def = NSMenuItem(title: "Use These Settings for New Binders", action: #selector(useAsDefault(_:)), keyEquivalent: "")
        def.target = self
        menu.addItem(def)
        if !store.presetNames.isEmpty {
            let del = NSMenuItem(title: "Delete Preset", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Delete Preset")
            for n in store.presetNames {
                let it = NSMenuItem(title: n, action: #selector(deletePreset(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = n
                sub.addItem(it)
            }
            del.submenu = sub
            menu.addItem(del)
        }
    }

    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let n = sender.representedObject as? String, let p = IBStore.shared.presets[n] else { return }
        change("Apply Preset \u{201C}\(n)\u{201D}") { d in d.settings = p }
    }

    @objc private func savePreset(_ sender: Any?) {
        let a = PluginAlert()
        a.messageText = "Save these settings as a preset"
        a.informativeText = "Captions, font, spacing, margins and the other settings of this binder. A preset of the same name is replaced."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        f.placeholderString = "Preset name"
        a.accessoryView = f
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal().rawValue == 1000 else { return }
        let name = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return }
        IBStore.shared.presets[name] = doc.settings
        IBStore.shared.savePresets()
    }

    @objc private func useAsDefault(_ sender: Any?) {
        IBStore.shared.defaults = doc.settings
        IBStore.shared.saveSettings()
    }

    @objc private func deletePreset(_ sender: NSMenuItem) {
        guard let n = sender.representedObject as? String else { return }
        IBStore.shared.presets.removeValue(forKey: n)
        IBStore.shared.savePresets()
    }

    // MARK: Binders (tabs)

    @objc private func tabChosen(_ sender: NSSegmentedControl) {
        let i = sender.selectedSegment
        guard i >= 0, i < docs.count, i != current else { return }
        switchTo(i)
    }

    private func switchTo(_ i: Int) {
        scheduleWatch()
        window.makeFirstResponder(nil)
        current = i
        mainGrid.select([])
        outsGrid.select([])
        activeGrid = mainGrid
        IBPreview.shared.close()
        refreshAll()
    }

    @objc private func newBinder(_ sender: Any?) {
        docs.append(IBDoc(settings: IBStore.shared.defaults))
        switchTo(docs.count - 1)
    }

    @objc private func openBinder(_ sender: Any?) {
        let paths = PluginKit.shared.choose(["title": "Open Binder", "prompt": "Open", "message": "InstaBinder working files (.instabinder) or binders made in InDesign (.indd, .idml)",
                                             "files": true, "folders": false, "types": ["instabinder", "indd", "idml"], "multiple": true])
        openFiles(paths)
    }

    @objc private func closeBinder(_ sender: Any?) {
        let d = doc
        if d.dirty { save(d) }
        docs.remove(at: current)
        if docs.isEmpty { docs.append(IBDoc(settings: IBStore.shared.defaults)) }
        switchTo(min(current, docs.count - 1))
    }

    private func openFiles(_ paths: [String]) {
        let indesign = paths.filter { $0.lowercased().hasSuffix(".indd") || $0.lowercased().hasSuffix(".idml") }
        if !indesign.isEmpty { openInDesignFiles(indesign) }
        let wanted = paths.filter { $0.lowercased().hasSuffix(".instabinder") }
        if wanted.isEmpty { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var opened: [(String, IBBinderFile?)] = []
            for p in wanted { opened.append((p, FileManager.default.contents(atPath: p).flatMap { IBBinderFile.read($0) })) }
            DispatchQueue.main.async {
                guard let s = self else { return }
                var last: Int? = nil
                for (p, f) in opened {
                    if let i = s.docs.firstIndex(where: { $0.savePath == p }) { last = i; continue }
                    guard let file = f else {
                        let a = PluginAlert()
                        a.messageText = "\u{201C}\(IBNames.base(p))\u{201D} could not be opened"
                        a.informativeText = "It is not an InstaBinder working file, or it was made by a newer InstaBinder. Nothing was changed."
                        a.alertStyle = .warning
                        a.runModal()
                        continue
                    }
                    let d = IBDoc(settings: file.settings)
                    d.name = file.name.isEmpty ? (IBNames.base(p) as NSString).deletingPathExtension : file.name
                    d.state = file.state
                    d.savePath = p
                    d.exportName = file.exportName
                    d.exportFolder = file.exportFolder
                    IBPictures.shared.learn(file.aspects)
                    // An empty new binder that was never touched gives its place to the opened one.
                    if s.docs.count == 1, s.docs[0].savePath == nil, s.docs[0].state.pages.isEmpty, s.docs[0].state.outs.isEmpty {
                        s.docs[0] = d
                        last = 0
                    } else {
                        s.docs.append(d)
                        last = s.docs.count - 1
                    }
                }
                if let l = last { s.switchTo(l) }
            }
        }
    }

    // MARK: Saving (the working file, through PhotoLab)

    private func scheduleSave(_ d: IBDoc) {
        d.dirty = true
        d.saveTimer?.invalidate()
        d.saveTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self, weak d] _ in
            guard let s = self, let dd = d else { return }
            s.save(dd)
        }
    }

    private func save(_ d: IBDoc, wait: Bool = false) {
        d.saveTimer?.invalidate()
        guard d.dirty else { return }
        if d.state.pages.isEmpty && d.state.outs.isEmpty && d.savePath == nil { d.dirty = false; return }
        if d.saving { d.saveAgain = true; return }
        var file = IBBinderFile()
        if d.name.isEmpty { d.name = d.defaultName }
        file.name = d.name
        file.settings = d.settings
        file.state = d.state
        file.exportName = d.exportName
        file.exportFolder = d.exportFolder
        for img in d.state.allImages { if let a = IBPictures.shared.aspect(img) { file.aspects[img] = a } }
        guard let data = file.data() else { return }
        var params: [String: Any] = ["data": data.base64EncodedString()]
        if let p = d.savePath { params["path"] = p }
        else if let folder = d.homeFolder { params["folder"] = folder; params["name"] = IBNames.safeFileName(d.name) + ".instabinder" }
        else { return }
        d.dirty = false
        d.saving = true
        let done = DispatchSemaphore(value: 0)
        saveQueue.async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.files.writeState", params, timeout: 60)
            DispatchQueue.main.async {
                d.saving = false
                if let path = r.result?["path"] as? String {
                    d.savePath = path
                    d.lastError = ""
                } else {
                    d.dirty = true
                    d.lastError = "The binder could not be saved: " + (r.message ?? "no answer") + ". Nothing was lost; it is tried again with the next change."
                    PluginKit.shared.log("W-IB-1 InstaBinder: a working file could not be saved", warn: true)
                }
                if d.saveAgain { d.saveAgain = false; if d.dirty { self?.save(d) } }
                self?.refreshStatus()
                self?.refreshTabs()
            }
            done.signal()
        }
        if wait { _ = done.wait(timeout: .now() + 5) }
    }

    /// Quitting (the window closed, or PhotoLab quits): every binder with changes is saved first.
    @objc private func willTerminate(_ n: Notification) {
        for d in docs where d.dirty {
            d.saveTimer?.invalidate()
            if d.saving { continue }          // already on its way to PhotoLab
            save(d, wait: true)
        }
    }

    // MARK: IBGridHost

    func pages(_ list: IBList) -> [IBPage] { return docs.isEmpty ? [] : doc.state.list(list) }

    func caption(_ page: IBPage) -> NSAttributedString {
        let d = doc
        let n = pageNumber(page), total = d.state.pages.count
        var global = IBCaptions.own(IBCaptions.globalTemplate(page, d.settings), page: page, number: n, total: total)
        global = rendered(global, page: page, seq: n)
        var p = page
        if IBCaptions.hasToken(p.custom) { p.custom = rendered(IBCaptions.own(p.custom, page: page, number: n, total: total), page: page, seq: n) }
        if page.customRef?.customCaption != nil { p.custom = "" }      // a layout with its own custom caption box
        return IBRender.caption(global: global, page: p, settings: d.settings)
    }

    /// A custom layout's own custom caption box gets the custom caption alone.
    func customCaption(_ page: IBPage) -> NSAttributedString? {
        guard page.customRef?.customCaption != nil, !page.custom.isEmpty else { return nil }
        let d = doc
        let n = pageNumber(page), total = d.state.pages.count
        var p = page
        p.custom = IBCaptions.hasToken(p.custom) ? rendered(IBCaptions.own(p.custom, page: page, number: n, total: total), page: page, seq: n) : p.custom
        return IBRender.caption(global: "", page: p, settings: d.settings)
    }

    /// PhotoLab's variables ({headline}, {datesort}...) worked out for the page's first picture; shown as typed
    /// until PhotoLab's answer arrives.
    private func rendered(_ text: String, page: IBPage, seq: Int) -> String {
        guard IBCaptions.hasToken(text), let path = page.images.first else { return text }
        let key = "\(path)\u{1}\(text)\u{1}\(seq)"
        if let r = renderCache[key] { return r }
        if renderPending[key] == nil {
            renderPending[key] = (path, text, seq)
            if !renderScheduled {
                renderScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.renderNow() }
            }
        }
        return text
    }

    private func renderNow() {
        renderScheduled = false
        let batch = renderPending
        renderPending.removeAll()
        if batch.isEmpty { return }
        let keys = Array(batch.keys)
        let items: [[String: Any]] = keys.map { k in ["path": batch[k]!.path, "text": batch[k]!.text, "seq": batch[k]!.seq] }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.template.render", ["items": items], timeout: 120)
            let texts = r.result?["texts"] as? [String]
            DispatchQueue.main.async {
                guard let s = self else { return }
                for (i, k) in keys.enumerated() { s.renderCache[k] = (texts != nil && i < texts!.count) ? texts![i] : batch[k]!.text }
                if s.renderCache.count > 20000 { s.renderCache.removeAll() }
                s.scheduleRedraw()
            }
        }
    }

    func canDropOnPage(_ payload: IBPayload, target: String) -> Bool { return doc.state.canDropOnPage(payload, target: target) }

    func gridDrop(_ grid: IBGridView, _ drag: IBGridDrag, _ target: IBGridTarget) {
        activeGrid = grid
        switch (drag, target) {
        case (.files(let paths), .insert(let at)):
            addFiles(paths, to: grid.list, at: at)
        case (.files(let paths), .zone):
            addFiles(paths, to: grid.list, at: grid.pages.count)
        case (.inside(let pl), .insert(let at)):
            switch pl {
            case .pages(let ids):
                change(ids.count == 1 ? "Move Page" : "Move Pages") { d in d.state.move(ids, to: grid.list, at: at) }
                grid.select(Set(ids))
                otherGrid(grid).select([])
            case .image(page: let pid, index: let idx):
                var newID: String?
                change("Take Picture Out") { d in
                    guard let p = d.state.takeOut(page: pid, index: idx) else { return }
                    newID = p.id
                    d.state.insert([p], into: grid.list, at: at)
                }
                if let n = newID { grid.select([n]) }
            }
        case (.layout(let id), .insert(let at)):
            insertLayout(id, into: grid, at: at)
        case (.layout(let id), .zone):
            insertLayout(id, into: grid, at: grid.pages.count)
        case (.inside(let pl), .zone(page: let page, zone: let zone)):
            change("Combine Pages") { d in d.state.drop(pl, onto: page, zone: zone) }
            grid.select([page])
        }
        refreshPageTools()
    }

    private func otherGrid(_ g: IBGridView) -> IBGridView { return g === mainGrid ? outsGrid : mainGrid }

    /// Dropped files: pictures become pages (a folder: its pictures, not its subfolders); .instabinder files open.
    private func addFiles(_ paths: [String], to list: IBList, at index: Int) {
        func isBinder(_ p: String) -> Bool { let l = p.lowercased(); return l.hasSuffix(".instabinder") || l.hasSuffix(".indd") || l.hasSuffix(".idml") }
        let binders = paths.filter { isBinder($0) }
        if !binders.isEmpty { openFiles(binders) }
        let rest = paths.filter { !isBinder($0) }
        if rest.isEmpty { return }
        let target = doc
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pics = IBFiles.pictures(in: rest)
            DispatchQueue.main.async {
                guard let s = self, s.docs.contains(where: { $0 === target }), target === s.doc else { return }
                let have = target.state.allImages
                let new = pics.filter { !have.contains($0) }
                let skipped = pics.count - new.count
                if !new.isEmpty {
                    let pages = new.map { IBPage(image: $0) }
                    s.change(new.count == 1 ? "Add Picture" : "Add Pictures") { d in d.state.insert(pages, into: list, at: index) }
                    (list == .main ? s.mainGrid : s.outsGrid).select(Set(pages.map { $0.id }), scrollTo: pages.first?.id)
                }
                if skipped > 0 { s.statusLabel.stringValue = "\(skipped) picture\(skipped == 1 ? " is" : "s are") in this binder already (left out)" }
                else if pics.isEmpty { s.statusLabel.stringValue = "No pictures InDesign can place were dropped (JPEG, TIFF, PSD, PNG, PDF...)" }
            }
        }
    }

    func gridSelectionChanged(_ grid: IBGridView) {
        if !grid.selection.isEmpty {
            activeGrid = grid
            let other = otherGrid(grid)
            if !other.selection.isEmpty { other.select([]) }
        }
        editRegistered = false
        refreshPageTools()
    }

    func gridPreview(_ grid: IBGridView) { IBPreview.shared.show(from: grid, host: self) }

    func gridDelete(_ grid: IBGridView) {
        let ids = grid.selectedIDsInOrder
        if ids.isEmpty { return }
        if grid.list == .main {
            change(ids.count == 1 ? "Move Page to Outs" : "Move Pages to Outs") { d in d.state.move(ids, to: .outs, at: d.state.outs.count) }
        } else {
            NSSound.beep()
        }
    }

    func gridMenu(_ grid: IBGridView) -> NSMenu? {
        activeGrid = grid
        let sel = selectedPages
        if sel.isEmpty { return nil }
        let m = NSMenu()
        m.autoenablesItems = false
        func add(_ t: String, _ a: Selector, _ on: Bool = true) {
            let it = NSMenuItem(title: t, action: a, keyEquivalent: "")
            it.target = self
            it.isEnabled = on
            m.addItem(it)
        }
        add("Preview (Space)", #selector(menuPreview(_:)))
        add("Crop\u{2026}", #selector(openCrop(_:)))
        m.addItem(NSMenuItem.separator())
        add("Break Up", #selector(menuBreakUp(_:)), sel.contains { $0.images.count > 1 })
        add("Relink\u{2026}", #selector(menuRelink(_:)), sel.contains { $0.images.contains { IBPictures.shared.isMissing($0) } })
        add(grid.list == .main ? "Move to Outs" : "Move to the Binder", #selector(menuMoveOther(_:)))
        m.addItem(NSMenuItem.separator())
        add("Pictures: As the Binder Is Set", #selector(menuFitDefault(_:)))
        add("Pictures: Fit", #selector(menuFit(_:)))
        add("Pictures: Fill", #selector(menuFill(_:)))
        return m
    }

    @objc private func menuPreview(_ s: Any?) { if let g = activeGrid { gridPreview(g) } }

    /// The crop tool for the selected pages (docs/INSTABINDER.md section 10); OK is one Undo step.
    @objc fileprivate func openCrop(_ s: Any?) {
        let sel = selectedPages
        if sel.isEmpty { statusLabel.stringValue = "Select the pages to crop first."; return }
        let d = doc
        IBCropTool.shared.open(pages: sel, turns: d.state.turns, settings: d.settings) { [weak self] ps, ts in
            guard let me = self, me.docs.contains(where: { $0 === d }) else { return }
            if d !== me.doc, let i = me.docs.firstIndex(where: { $0 === d }) { me.switchTo(i) }
            me.change("Crop") { dd in
                // only pages still as they were when the crop tool opened (same pictures, same layout)
                for p in ps { dd.state.update(p.id) { q in if q.images == p.images && q.layout == p.layout { q.crops = p.crops } } }
                dd.state.turns = ts
            }
        }
    }

    @objc private func menuBreakUp(_ s: Any?) {
        let ids = selectedPages.filter { $0.images.count > 1 }.map { $0.id }
        change("Break Up") { d in for id in ids { d.state.breakUp(id) } }
    }

    @objc private func menuMoveOther(_ s: Any?) {
        guard let g = activeGrid else { return }
        let ids = g.selectedIDsInOrder
        let to: IBList = g.list == .main ? .outs : .main
        change(to == .outs ? "Move to Outs" : "Move to the Binder") { d in d.state.move(ids, to: to, at: d.state.list(to).count) }
    }

    @objc private func menuFitDefault(_ s: Any?) { editSelected("Pictures As Set") { $0.fit = "" } }
    @objc private func menuFit(_ s: Any?) { editSelected("Pictures Fit") { $0.fit = "fit" } }
    @objc private func menuFill(_ s: Any?) { editSelected("Pictures Fill") { $0.fit = "fill" } }

    // MARK: Window

    /// The window closing ends InstaBinder: willTerminate saves what has changed.
    func windowWillClose(_ notification: Notification) {
        IBPreview.shared.close()
    }
}

// MARK: - Export through InDesign (release 2, docs/INSTABINDER.md section 6)

extension IBWindowController {
    enum ExportKind { case selectedCombined, selectedIndividual, full }

    private static let refreshItem = "\u{1}refresh"

    fileprivate func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.controlSize = .small
        b.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        return b
    }

    fileprivate func setUpExportControls() {
        for p in [pdfPresetPopup, viewPresetPopup] {
            p.target = self
            p.action = #selector(presetPopupChosen(_:))
            p.translatesAutoresizingMaskIntoConstraints = false
            p.widthAnchor.constraint(equalToConstant: 200).isActive = true
        }
        for c in [inddCheck, idmlCheck, pdfCheck, viewCheck] { c.target = self; c.action = #selector(exportChoiceChanged(_:)) }
        indesignPopup.target = self
        indesignPopup.action = #selector(indesignChosen(_:))
        exportButtons = [("Export Selected Pages (Combined)", #selector(exportSelectedCombined(_:))),
                         ("Export Selected Pages (Individual)", #selector(exportSelectedIndividual(_:))),
                         ("Export Full Binder", #selector(exportFull(_:)))].map { pair -> NSButton in
            let b = NSButton(title: pair.0, target: self, action: pair.1)
            b.bezelStyle = .rounded
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 260).isActive = true
            return b
        }
        nameField.placeholderString = "Asked when exporting"
        nameField.target = self
        nameField.action = #selector(exportNameChanged(_:))
        nameField.cell?.sendsActionOnEndEditing = true
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.widthAnchor.constraint(equalToConstant: 250).isActive = true
        nameField.toolTip = "The name of the exported files. Single pages get their shot added (name_DSC1234), the View PDF gets _View. A name already used gets _R, _RA... (nothing is written over)."
        folderLabel.font = NSFont.systemFont(ofSize: 11)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        exportStatus.font = NSFont.systemFont(ofSize: 11)
        exportStatus.textColor = .secondaryLabelColor
        exportStatus.translatesAutoresizingMaskIntoConstraints = false
        exportStatus.widthAnchor.constraint(equalToConstant: 270).isActive = true
        stopButton.target = self
        stopButton.action = #selector(stopExport(_:))
        stopButton.bezelStyle = .rounded
        stopButton.isEnabled = false
        fillPresetPopups()
        fillInDesign()
    }

    fileprivate func fillPresetPopups() {
        let known = IBStore.shared.knownPDFPresets
        for (p, want) in [(pdfPresetPopup, doc.settings.pdfPreset), (viewPresetPopup, doc.settings.viewPreset)] {
            p.removeAllItems()
            var names = known
            if !names.contains(want) { names.insert(want, at: 0) }
            p.addItems(withTitles: names)
            p.menu?.addItem(NSMenuItem.separator())
            let r = NSMenuItem(title: "Refresh List from InDesign", action: nil, keyEquivalent: "")
            r.representedObject = IBWindowController.refreshItem
            p.menu?.addItem(r)
            p.selectItem(withTitle: want)
        }
    }

    fileprivate func fillInDesign() {
        indesignPopup.removeAllItems()
        if indesignCopies.isEmpty {
            indesignPopup.addItem(withTitle: "No InDesign on this Mac")
            indesignPopup.isEnabled = false
            return
        }
        indesignPopup.isEnabled = indesignCopies.count > 1
        for c in indesignCopies {
            indesignPopup.addItem(withTitle: "InDesign \(IBInDesign.year(c.major)) (\(c.version))")
            indesignPopup.lastItem?.representedObject = c.path
        }
        let want = IBStore.shared.indesignPath
        if let i = indesignCopies.firstIndex(where: { $0.path == want }) { indesignPopup.selectItem(at: i) } else { indesignPopup.selectItem(at: 0) }
    }

    fileprivate func refreshExportTools() {
        let s = doc.settings
        if pdfPresetPopup.titleOfSelectedItem != s.pdfPreset || viewPresetPopup.titleOfSelectedItem != s.viewPreset { fillPresetPopups() }
        inddCheck.state = s.makeIndd ? .on : .off
        idmlCheck.state = s.makeIdml ? .on : .off
        pdfCheck.state = s.makePdf ? .on : .off
        viewCheck.state = s.makeView ? .on : .off
        if nameField.currentEditor() == nil { nameField.stringValue = doc.exportName }
        folderLabel.stringValue = doc.exportFolder.isEmpty ? "Export Location: asked when exporting" : "Export Location: " + doc.exportFolder
        for b in exportButtons { b.isEnabled = !exporting }
        stopButton.isEnabled = exporting
    }

    @objc fileprivate func presetPopupChosen(_ sender: NSPopUpButton) {
        if (sender.selectedItem?.representedObject as? String) == IBWindowController.refreshItem {
            fillPresetPopups()
            refreshPresetsFromInDesign()
            return
        }
        exportChoiceChanged(sender)
    }

    @objc fileprivate func exportChoiceChanged(_ sender: Any?) {
        let pdf = pdfPresetPopup.titleOfSelectedItem ?? doc.settings.pdfPreset
        let view = viewPresetPopup.titleOfSelectedItem ?? doc.settings.viewPreset
        change("Change Export Settings") { d in
            d.settings.pdfPreset = pdf
            d.settings.viewPreset = view
            d.settings.makeIndd = inddCheck.state == .on
            d.settings.makeIdml = idmlCheck.state == .on
            d.settings.makePdf = pdfCheck.state == .on
            d.settings.makeView = viewCheck.state == .on
        }
    }

    @objc fileprivate func indesignChosen(_ sender: NSPopUpButton) {
        IBStore.shared.indesignPath = sender.selectedItem?.representedObject as? String ?? ""
        IBStore.shared.saveSettings()
    }

    @objc fileprivate func exportNameChanged(_ sender: Any?) {
        let typed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = typed.isEmpty ? "" : IBExport.cleanName(typed)
        if clean == doc.exportName { return }
        doc.exportName = clean
        nameField.stringValue = clean
        scheduleSave(doc)
    }

    @objc fileprivate func chooseExportFolder(_ sender: Any?) {
        let d = doc
        let chosen = PluginKit.shared.choose(["title": "Export Location", "prompt": "Choose", "message": "Where this binder's exports (and its working file) go",
                                              "folders": true, "files": false, "start": d.homeFolder ?? ""])
        guard let f = chosen.first else { return }
        d.exportFolder = f
        moveWorkingFile(d)
        scheduleSave(d)
        refreshExportTools()
    }

    @objc fileprivate func clearExportFolder(_ sender: Any?) {
        doc.exportFolder = ""
        scheduleSave(doc)
        refreshExportTools()
    }

    /// The working file follows the export location (through PhotoLab: moved, never written over).
    fileprivate func moveWorkingFile(_ d: IBDoc) {
        guard let p = d.savePath, !d.exportFolder.isEmpty, IBNames.folder(p) != d.exportFolder else { return }
        let folder = d.exportFolder
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.files.moveTo", ["path": p, "folder": folder, "name": IBNames.base(p)], timeout: 60)
            DispatchQueue.main.async {
                if let np = r.result?["path"] as? String { d.savePath = np; d.lastError = "" }
                else { d.lastError = "The working file could not be moved to the export location: " + (r.message ?? "no answer") + ". It stays where it was." }
                self?.refreshStatus()
            }
        }
    }

    // MARK: Talking to InDesign

    fileprivate func engine() -> IBInDesignMac {
        let res = Bundle.main.resourcePath ?? ""
        let script = (try? String(contentsOfFile: (res as NSString).appendingPathComponent("ib_engine.jsx"), encoding: .utf8)) ?? ""
        let e = IBInDesignMac(script: script)
        let want = IBStore.shared.indesignPath
        e.appPath = indesignCopies.first(where: { $0.path == want })?.path ?? indesignCopies.first?.path ?? ""
        return e
    }

    fileprivate var templatePath: String {
        return ((Bundle.main.resourcePath ?? "") as NSString).appendingPathComponent("InstaBinderPage_base.idml")
    }

    fileprivate func needInDesign() -> Bool {
        if !indesignCopies.isEmpty { return true }
        let a = PluginAlert()
        a.messageText = "InDesign is not on this Mac"
        a.informativeText = "Binders can be arranged here; exporting needs InDesign. Save the binder (it saves itself) and export it on a Mac that has InDesign. Nothing was changed."
        a.alertStyle = .warning
        a.runModal()
        return false
    }

    fileprivate func refreshPresetsFromInDesign() {
        guard needInDesign() else { return }
        let e = engine()
        exportStatus.stringValue = "Asking InDesign for its PDF presets\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = e.run(["action": "ping"], timeout: 300)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let res = r.result, (res["ok"] as? Bool) == true, let list = res["presets"] as? [String], !list.isEmpty {
                    IBStore.shared.pdfPresets = list
                    IBStore.shared.saveSettings()
                    s.fillPresetPopups()
                    s.exportStatus.stringValue = "\(list.count) PDF presets from InDesign \(res["version"] as? String ?? "")"
                } else {
                    s.exportStatus.stringValue = "InDesign did not list its presets: " + (r.error ?? (r.result?["error"] as? String ?? "no answer"))
                }
            }
        }
    }

    @objc fileprivate func importJobOptions(_ sender: Any?) {
        guard needInDesign() else { return }
        let chosen = PluginKit.shared.choose(["title": "Import .joboptions", "prompt": "Import", "message": "An Adobe PDF settings file: InDesign adds it to its PDF presets (Acrobat and the other Adobe apps see it too)",
                                              "files": true, "folders": false, "types": ["joboptions"]])
        guard let f = chosen.first else { return }
        let e = engine()
        exportStatus.stringValue = "InDesign is importing the preset\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = e.run(["action": "import_preset", "preset_file": f, "guess_name": (IBNames.base(f) as NSString).deletingPathExtension], timeout: 300)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let res = r.result, (res["ok"] as? Bool) == true, let added = res["preset"] as? String {
                    if let list = res["presets"] as? [String], !list.isEmpty { IBStore.shared.pdfPresets = list; IBStore.shared.saveSettings() }
                    s.change("Choose PDF Preset") { d in d.settings.pdfPreset = added }
                    s.fillPresetPopups()
                    s.exportStatus.stringValue = "Imported \u{201C}\(added)\u{201D} and chose it as the PDF preset"
                } else {
                    s.exportStatus.stringValue = "The preset was not imported: " + (r.error ?? (r.result?["error"] as? String ?? "no answer"))
                }
            }
        }
    }

    @objc fileprivate func showPresetSettings(_ sender: Any?) {
        guard needInDesign() else { return }
        let e = engine()
        let names = [("PDF", doc.settings.pdfPreset), ("View PDF", doc.settings.viewPreset)]
        exportStatus.stringValue = "Asking InDesign for the presets' settings\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var text = ""
            for (what, name) in names {
                let r = e.run(["action": "preset_info", "preset": name], timeout: 300)
                text += "\(what): \(name)\n"
                if let info = r.result?["info"] as? [String: String] {
                    text += IBWindowController.describePreset(info) + "\n\n"
                } else {
                    text += "   " + (r.error ?? (r.result?["error"] as? String ?? "no answer")) + "\n\n"
                }
            }
            DispatchQueue.main.async {
                self?.exportStatus.stringValue = ""
                let a = PluginAlert()
                a.messageText = "PDF preset settings"
                a.informativeText = text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\nPresets are edited in InDesign (File > Adobe PDF Presets > Define)."
                a.runModal()
            }
        }
    }

    static func describePreset(_ i: [String: String]) -> String {
        let labels: [(String, String)] = [("acrobatCompatibility", "Compatibility"), ("standardsCompliance", "Standard"),
                                          ("colorBitmapSampling", "Colour images: resampling"), ("colorBitmapSamplingDPI", "Colour images: ppi"),
                                          ("colorBitmapCompression", "Colour images: compression"), ("colorBitmapQuality", "Colour images: quality"),
                                          ("grayscaleBitmapSamplingDPI", "Greyscale images: ppi"), ("pdfColorSpace", "Colour conversion"),
                                          ("includeICCProfiles", "ICC profiles"), ("optimizePDF", "Optimized for fast web view"),
                                          ("cropMarks", "Crop marks"), ("useDocumentBleedWithPDF", "Document bleed"), ("subsetFontsBelow", "Subset fonts below %"),
                                          ("description", "Description")]
        var lines: [String] = []
        for (k, l) in labels { if let v = i[k], !v.isEmpty { lines.append("   \(l): \(v)") } }
        return lines.joined(separator: "\n")
    }

    // MARK: Exporting

    @objc fileprivate func exportSelectedCombined(_ sender: Any?) { startExport(.selectedCombined) }
    @objc fileprivate func exportSelectedIndividual(_ sender: Any?) { startExport(.selectedIndividual) }
    @objc fileprivate func exportFull(_ sender: Any?) { startExport(.full) }
    @objc fileprivate func stopExport(_ sender: Any?) { stopFlag.value = 1; exportStatus.stringValue = "Stopping after the document InDesign is making\u{2026}" }

    fileprivate func askName(_ suggested: String) -> String? {
        let a = PluginAlert()
        a.messageText = "File name for the export"
        a.informativeText = "Single pages get their shot added, the View PDF gets _View. Type it in the File Name field to not be asked again."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        f.stringValue = suggested
        a.accessoryView = f
        a.addButton(withTitle: "Export")
        a.addButton(withTitle: "Cancel")
        guard a.runModal().rawValue == 1000 else { return nil }
        let n = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? nil : IBExport.cleanName(n)
    }

    fileprivate func startExport(_ kind: ExportKind) {
        if exporting { return }
        window.makeFirstResponder(nil)
        let d = doc
        var pages: [IBPage]
        if kind == .full {
            pages = d.state.pages
        } else {
            if activeGrid === outsGrid && !outsGrid.selection.isEmpty {
                exportStatus.stringValue = "Pages in Outs are never exported. Select pages of the binder."
                return
            }
            let sel = mainGrid.selection
            pages = d.state.pages.filter { sel.contains($0.id) }
        }
        if pages.isEmpty { exportStatus.stringValue = kind == .full ? "The binder has no pages yet." : "Select the pages to export first."; return }
        let outputs = IBOutputs(d.settings)
        if !outputs.any { exportStatus.stringValue = "Tick at least one of Indd, IDML, PDF, View PDF."; return }
        guard needInDesign() else { return }
        var name = d.exportName, folder = d.exportFolder
        if name.isEmpty && folder.isEmpty {
            let r = PluginKit.shared.choose(["title": "Export", "prompt": "Export", "message": "Where the exported files go, and their name",
                                             "saveName": d.defaultName, "start": d.homeFolder ?? ""])
            guard let path = r.first else { return }
            folder = IBNames.folder(path)
            name = IBExport.cleanName(IBNames.base(path))
        } else if folder.isEmpty {
            let r = PluginKit.shared.choose(["title": "Export", "prompt": "Export Here", "message": "Where the exported files go",
                                             "folders": true, "files": false, "start": d.homeFolder ?? ""])
            guard let f = r.first else { return }
            folder = f
        } else if name.isEmpty {
            guard let n = askName(d.defaultName) else { return }
            name = n
        }
        let sets: [IBExportSet] = kind == .selectedIndividual
            ? pages.map { IBExportSet(base: name + "_" + IBExport.shotsName($0), pages: [$0]) }
            : [IBExportSet(base: name, pages: pages)]
        // Captions with InstaBinder's own variables now; PhotoLab's below (off the main thread).
        let total = d.state.pages.count
        var captions: [String: (global: String, custom: String)] = [:]
        var numbers: [String: Int] = [:]
        for p in pages {
            let n = pageNumber(p)
            numbers[p.id] = n
            captions[p.id] = (IBCaptions.own(IBCaptions.globalTemplate(p, d.settings), page: p, number: n, total: total),
                              IBCaptions.own(p.custom, page: p, number: n, total: total))
        }
        var aspects: [String: CGFloat] = [:]
        for p in pages { for img in p.images { if let a = IBPictures.shared.aspect(img) { aspects[img] = a } } }
        let settings = d.settings, template = templatePath, env = engine(), turnsNow = d.state.turns
        let exportName = d.exportName, exportFolder = d.exportFolder, binderName = d.name.isEmpty ? name : d.name
        exporting = true
        stopFlag.value = 0
        refreshExportTools()
        exportStatus.stringValue = "Checking the pictures\u{2026}"
        let stop = stopFlag
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let images = Array(Set(pages.flatMap { $0.images })).sorted()
            let missing = images.filter { !FileManager.default.fileExists(atPath: $0) }
            if !missing.isEmpty {
                DispatchQueue.main.async { self?.finishExport(nil, folder: folder, missing: missing) }
                return
            }
            var asp = aspects
            for img in images where asp[img] == nil {
                if let i = PluginKit.shared.picture(img, maxPixels: 256), let r = i.representations.first, r.pixelsWide > 0, r.pixelsHigh > 0 {
                    asp[img] = CGFloat(r.pixelsWide) / CGFloat(r.pixelsHigh)
                }
            }
            var caps = captions
            var items: [[String: Any]] = []
            var keys: [(String, Bool)] = []
            for p in pages {
                guard let c = caps[p.id], let first = p.images.first else { continue }
                if IBCaptions.hasToken(c.global) { items.append(["path": first, "text": c.global, "seq": numbers[p.id] ?? 1]); keys.append((p.id, true)) }
                if IBCaptions.hasToken(c.custom) { items.append(["path": first, "text": c.custom, "seq": numbers[p.id] ?? 1]); keys.append((p.id, false)) }
            }
            if !items.isEmpty, let texts = PluginKit.shared.callAndWait("host.template.render", ["items": items], timeout: 300).result?["texts"] as? [String],
                texts.count == keys.count {
                for (i, k) in keys.enumerated() {
                    if var c = caps[k.0] { if k.1 { c.global = texts[i] } else { c.custom = texts[i] }; caps[k.0] = c }
                }
            }
            let exporter = IBExporter(env: env)
            let report = exporter.run(sets, folder: folder, outputs: outputs, settings: settings, template: template, captions: caps,
                                      aspect: { asp[$0] }, turns: turnsNow, binderLabel: { one in
                var f = IBBinderFile()
                f.name = binderName
                f.settings = settings
                f.state.pages = one.pages
                for p in one.pages { for img in p.images { if let t = turnsNow[img] { f.state.turns[img] = t } } }
                f.exportName = exportName
                f.exportFolder = exportFolder
                for p in one.pages { for img in p.images { if let a = asp[img] { f.aspects[img] = a } } }
                return f.data().flatMap { String(data: $0, encoding: .utf8) } ?? ""
            }, stop: { stop.value != 0 }, progress: { k, n in
                DispatchQueue.main.async {
                    self?.exportStatus.stringValue = n == 1 ? "InDesign is making the binder (\(pages.count) page\(pages.count == 1 ? "" : "s"))\u{2026}"
                        : "InDesign is making \(min(k + 1, n)) of \(n)\u{2026}"
                }
            })
            let learned = asp
            DispatchQueue.main.async {
                IBPictures.shared.learn(learned)
                self?.finishExport(report, folder: folder, missing: [])
            }
        }
    }

    fileprivate func finishExport(_ report: IBExportReport?, folder: String, missing: [String]) {
        exporting = false
        refreshExportTools()
        if !missing.isEmpty {
            exportStatus.stringValue = "Not exported: \(missing.count) picture\(missing.count == 1 ? " is" : "s are") missing."
            let a = PluginAlert()
            a.messageText = "Not exported: pictures are missing"
            var names = missing.prefix(10).map { IBNames.base($0) }.joined(separator: "\n")
            if missing.count > 10 { names += "\n\u{2026} and \(missing.count - 10) more" }
            a.informativeText = names + "\n\nThey are not where the binder links them (moved, renamed or the share is not connected). Nothing was written."
            a.alertStyle = .warning
            a.runModal()
            return
        }
        guard let r = report else { return }
        PluginKit.shared.log("InstaBinder: export made \(r.made.count) file(s), \(r.failed.count) document(s) failed\(r.stopped ? ", stopped" : "")")
        if !r.made.isEmpty { PluginKit.shared.foldersChanged([folder]) }
        var t = "Exported \(r.made.count) file\(r.made.count == 1 ? "" : "s") to \u{201C}\(IBNames.base(folder))\u{201D}"
        if !r.failed.isEmpty { t += "; \(r.failed.count) failed" }
        if r.stopped { t += "; stopped" }
        exportStatus.stringValue = t
        if !r.failed.isEmpty || !r.notes.isEmpty {
            let a = PluginAlert()
            a.messageText = r.failed.isEmpty ? "Exported, with notes from InDesign" : "Some files were not exported"
            var lines = r.failed.prefix(8).map { "\($0.name): \($0.why)" }
            lines += r.notes.prefix(8)
            a.informativeText = lines.joined(separator: "\n") + (r.failed.isEmpty ? "" : "\n\nNothing was written over; files made before the failure are kept.")
            a.alertStyle = r.failed.isEmpty ? .informational : .warning
            a.runModal()
        }
    }
}

// MARK: - Links (release 4): opening InDesign binders, missing pictures, Relink, changed pictures

extension IBWindowController {
    /// PhotoLab watches every picture of the open binders (host.watch) and says when one changes.
    fileprivate func scheduleWatch() {
        if watchScheduled { return }
        watchScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let s = self else { return }
            s.watchScheduled = false
            var all = Set<String>()
            for d in s.docs { all.formUnion(d.state.allImages) }
            if all == s.watched { return }
            s.watched = all
            let list = Array(all)
            DispatchQueue.global(qos: .utility).async {
                let r = PluginKit.shared.callAndWait("host.watch", ["files": list], timeout: 30)
                if let m = r.message { PluginKit.shared.log("W-IB-3 InstaBinder: PhotoLab is not watching the pictures: \(m)", warn: true) }
            }
        }
    }

    /// Pictures that changed (PhotoLab's notice, or Check Links): drawn again from PhotoLab.
    fileprivate func filesChanged(_ files: [String], checked: Bool) {
        let mine = files.filter { f in docs.contains { $0.state.allImages.contains(f) } }
        if mine.isEmpty {
            if checked { statusLabel.stringValue = "Links checked: nothing changed." }
            return
        }
        IBPictures.shared.forget(mine)
        scheduleRedraw()
        refreshPageTools()
        statusLabel.stringValue = "\(mine.count) picture\(mine.count == 1 ? "" : "s") changed and \(mine.count == 1 ? "was" : "were") read again."
    }

    /// Cmd-R: every picture of this binder looked at (size and date); changed or missing ones read again.
    @objc fileprivate func checkLinks(_ sender: Any?) {
        let images = Array(doc.state.allImages)
        let stamps = IBPictures.shared.stamps
        let missing = images.filter { IBPictures.shared.isMissing($0) }
        statusLabel.stringValue = "Checking \(images.count) picture\(images.count == 1 ? "" : "s")\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var changed: [String] = []
            for p in images {
                let now = IBPictures.stamp(p)
                if now == nil { if !missing.contains(p) { changed.append(p) }; continue }
                if missing.contains(p) || (stamps[p] != nil && stamps[p] != now) { changed.append(p) }
            }
            DispatchQueue.main.async { self?.filesChanged(changed, checked: true) }
        }
    }

    /// Relink: choose where the first missing picture of the selection is now; every other missing picture
    /// of the binder that is in that folder under its name follows. One Undo step.
    @objc fileprivate func menuRelink(_ sender: Any?) {
        let d = doc
        let all = Array(d.state.allImages)
        guard let first = selectedPages.flatMap({ $0.images }).first(where: { IBPictures.shared.isMissing($0) }) else { return }
        let start = IBNames.folder(first)
        let chosen = PluginKit.shared.choose(["title": "Relink \(IBNames.base(first))", "prompt": "Relink",
                                              "message": "Where \u{201C}\(IBNames.base(first))\u{201D} is now. Other missing pictures found in the same folder under their names are relinked too.",
                                              "files": true, "folders": false, "types": Array(IBNames.pictureExtensions), "start": start])
        guard let target = chosen.first else { return }
        statusLabel.stringValue = "Relinking\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var map: [String: String] = [first: target]
            let folder = IBNames.folder(target)
            for p in all where p != first && !FileManager.default.fileExists(atPath: p) {
                let candidate = (folder as NSString).appendingPathComponent(IBNames.base(p))
                if FileManager.default.fileExists(atPath: candidate) { map[p] = candidate }
            }
            DispatchQueue.main.async {
                guard let s = self, s.docs.contains(where: { $0 === d }) else { return }
                if d !== s.doc, let i = s.docs.firstIndex(where: { $0 === d }) { s.switchTo(i) }
                IBPictures.shared.forget(Array(map.keys) + Array(map.values))
                s.change(map.count == 1 ? "Relink" : "Relink \(map.count) Pictures") { dd in dd.state.relink(map) }
                s.statusLabel.stringValue = "Relinked \(map.count) picture\(map.count == 1 ? "" : "s")."
            }
        }
    }

    /// .indd / .idml: InstaBinder's own (its label: exactly as exported) or rebuilt from what InDesign reads.
    fileprivate func openInDesignFiles(_ paths: [String]) {
        let copies = indesignCopies
        let eng = engine()
        for path in paths {
            if let i = docs.firstIndex(where: { $0.exportFolder == IBNames.folder(path) && $0.exportName == IBExport.cleanName(IBNames.base(path)) }) {
                switchTo(i)
                continue
            }
            statusLabel.stringValue = "Opening \(IBNames.base(path))\u{2026}"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var file: IBBinderFile? = nil
                var notes: [String] = []
                var problem = ""
                if path.lowercased().hasSuffix(".idml"), let l = IBImport.idmlLabel(path) { file = IBImport.fromLabel(l) }
                if file == nil {
                    if copies.isEmpty {
                        problem = "Opening this binder needs InDesign (it was not made by InstaBinder, or it is an .indd). InDesign is not on this Mac. Nothing was changed."
                    } else {
                        let r = eng.run(["action": "read", "path": path], timeout: 600)
                        if let res = r.result, (res["ok"] as? Bool) == true {
                            if let l = res["label"] as? String, let f = IBImport.fromLabel(l) {
                                file = f
                            } else {
                                let got = IBImport.pages(fromRead: res["pages"] as? [[String: Any]] ?? [])
                                var f = IBBinderFile()
                                f.settings = IBStore.shared.defaults
                                f.state.pages = got.pages
                                file = f
                                notes.append("Rebuilt from the InDesign file (not made by InstaBinder): \(got.pages.count) page\(got.pages.count == 1 ? "" : "s"); the text of each page is kept as its own caption. Crops made in InDesign are not carried over.")
                                if got.skipped > 0 { notes.append("\(got.skipped) page\(got.skipped == 1 ? "" : "s") with no picture or more than 4 were left out.") }
                                if got.missing > 0 { notes.append("\(got.missing) picture\(got.missing == 1 ? " is" : "s are") missing (red): select the page, right-click > Relink.") }
                            }
                        } else {
                            problem = "InDesign could not read it: " + (r.error ?? (r.result?["error"] as? String ?? "no answer")) + ". Nothing was changed."
                        }
                    }
                }
                DispatchQueue.main.async {
                    guard let s = self else { return }
                    guard let f = file else {
                        s.statusLabel.stringValue = ""
                        let a = PluginAlert()
                        a.messageText = "\u{201C}\(IBNames.base(path))\u{201D} could not be opened"
                        a.informativeText = problem
                        a.alertStyle = .warning
                        a.runModal()
                        return
                    }
                    let stem = (IBNames.base(path) as NSString).deletingPathExtension
                    let d = IBDoc(settings: f.settings)
                    d.name = f.name.isEmpty ? stem : f.name
                    d.state = f.state
                    d.exportFolder = IBNames.folder(path)
                    d.exportName = IBExport.cleanName(stem)
                    IBPictures.shared.learn(f.aspects)
                    if s.docs.count == 1, s.docs[0].savePath == nil, s.docs[0].state.pages.isEmpty, s.docs[0].state.outs.isEmpty {
                        s.docs[0] = d
                        s.switchTo(0)
                    } else {
                        s.docs.append(d)
                        s.switchTo(s.docs.count - 1)
                    }
                    s.scheduleSave(d)
                    s.statusLabel.stringValue = "Opened \(IBNames.base(path)): its working file is made next to it."
                    if !notes.isEmpty {
                        let a = PluginAlert()
                        a.messageText = "Opened \u{201C}\(IBNames.base(path))\u{201D}"
                        a.informativeText = notes.joined(separator: "\n\n")
                        a.runModal()
                    }
                }
            }
        }
    }
}

// MARK: - Custom layouts (release 5)

extension IBWindowController {
    /// A layout from the shelf becomes an empty page of that layout (only one of the binder's page size).
    fileprivate func insertLayout(_ id: String, into grid: IBGridView, at index: Int) {
        guard let ref = IBLayoutLibrary.shared.layout(id) else { return }
        if !ref.fitsBinder {
            let a = PluginAlert()
            a.messageText = "This template is not the same size as the binder you are making."
            a.informativeText = "\u{201C}\(ref.name)\u{201D} is \(Int(ref.width.rounded())) x \(Int(ref.height.rounded())) pt; the binder's pages are 792 x 612 pt (US Letter landscape). Nothing was added."
            a.alertStyle = .warning
            a.runModal()
            return
        }
        let page = IBPage(custom: ref)
        change("Add Layout Page") { d in d.state.insert([page], into: grid.list, at: index) }
        grid.select([page.id], scrollTo: page.id)
        statusLabel.stringValue = "Drag pictures (pages) onto the slots of \u{201C}\(ref.name)\u{201D}."
    }

    /// .indd / .idml dropped on the shelf: InDesign makes a layout of each page that has an empty frame.
    fileprivate func importLayouts(_ paths: [String]) {
        guard needInDesign() else { return }
        let eng = engine()
        let folder = IBExport.layoutsFolder
        statusLabel.stringValue = "InDesign is importing \(paths.count == 1 ? "the layout" : "\(paths.count) layout files")\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var made = 0, skipped = 0, wrongSize = 0
            var problems: [String] = []
            let mk = PluginKit.shared.callAndWait("host.files.makeFolders", ["paths": [folder]], timeout: 30)
            if let m = mk.message { problems.append("The layouts folder could not be made: \(m)") }
            if problems.isEmpty {
                for p in paths {
                    let r = eng.run(["action": "import_layouts", "path": p, "folder": folder, "prefix": ibNewID()], timeout: 900)
                    if let res = r.result, (res["ok"] as? Bool) == true {
                        let ls = res["layouts"] as? [[String: Any]] ?? []
                        made += ls.count
                        skipped += (res["skipped"] as? NSNumber)?.intValue ?? 0
                        wrongSize += ls.compactMap { IBCustomRef(json: $0) }.filter { !$0.fitsBinder }.count
                    } else {
                        problems.append(IBNames.base(p) + ": " + (r.error ?? (r.result?["error"] as? String ?? "no answer")))
                    }
                }
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                IBLayoutLibrary.shared.reload()
                s.shelf.reload()
                s.statusLabel.stringValue = "Imported \(made) layout\(made == 1 ? "" : "s")."
                var notes = problems
                if skipped > 0 { notes.append("\(skipped) page\(skipped == 1 ? " has" : "s have") no empty frame (no picture slot) and \(skipped == 1 ? "was" : "were") left out.") }
                if wrongSize > 0 { notes.append("\(wrongSize) layout\(wrongSize == 1 ? " is" : "s are") not US Letter landscape (orange edge): \(wrongSize == 1 ? "it" : "they") can't go into a binder.") }
                if !notes.isEmpty {
                    let a = PluginAlert()
                    a.messageText = made > 0 ? "Layouts imported, with notes" : "No layout was imported"
                    a.informativeText = notes.joined(separator: "\n\n")
                    a.alertStyle = problems.isEmpty ? .informational : .warning
                    a.runModal()
                }
            }
        }
    }

    fileprivate func deleteLayouts(_ ids: [String]) {
        let names = ids.compactMap { IBLayoutLibrary.shared.layout($0)?.name }
        let a = PluginAlert()
        a.messageText = ids.count == 1 ? "Delete the layout \u{201C}\(names.first ?? "")\u{201D}?" : "Delete \(ids.count) layouts?"
        a.informativeText = "They go to the Trash. Pages already made with them keep their shape, but can't be exported on this Mac until the layout is imported again."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal().rawValue == 1000 else { return }
        let files = ids.flatMap { IBLayoutLibrary.shared.files($0) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.files.trash", ["paths": files], timeout: 60)
            DispatchQueue.main.async {
                IBLayoutLibrary.shared.reload()
                self?.shelf.reload()
                if let m = r.message { self?.statusLabel.stringValue = "Not deleted: " + m }
            }
        }
    }

    fileprivate func exportLayouts(_ ids: [String]) {
        let chosen = PluginKit.shared.choose(["title": "Export Layouts", "prompt": "Export Here", "message": "Where the layouts go (each is an .idml with its preview and description; drop the .idml on another Mac's shelf, or copy all three into its Layouts folder)",
                                              "folders": true, "files": false])
        guard let f = chosen.first else { return }
        let files = ids.flatMap { IBLayoutLibrary.shared.files($0) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.files.copy", ["sources": files, "into": f, "conflict": "keepBoth"], timeout: 600)
            DispatchQueue.main.async {
                let n = (r.result?["done"] as? [Any])?.count ?? 0
                self?.statusLabel.stringValue = r.message.map { "Not exported: " + $0 } ?? "Exported \(ids.count) layout\(ids.count == 1 ? "" : "s") (\(n) files)."
                if r.message == nil { PluginKit.shared.foldersChanged([f]) }
            }
        }
    }
}

/// What dropped files hold (off the main thread: folders may be on a share).
enum IBFiles {
    /// The pictures among `paths`: files as they are, a folder's pictures (not its subfolders), by name.
    static func pictures(in paths: [String]) -> [String] {
        var out: [String] = []
        let fm = FileManager.default
        for p in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let names = ((try? fm.contentsOfDirectory(atPath: p)) ?? []).filter { IBNames.isPicture($0) }
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                for n in names {
                    let full = (p as NSString).appendingPathComponent(n)
                    var d: ObjCBool = false
                    if fm.fileExists(atPath: full, isDirectory: &d), !d.boolValue { out.append(full) }
                }
            } else if IBNames.isPicture(IBNames.base(p)) {
                out.append(p)
            }
        }
        return out
    }
}
