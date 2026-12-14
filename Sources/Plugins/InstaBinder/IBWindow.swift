// IBWindow.swift - InstaBinder's window (docs/INSTABINDER.md section 2): binders as tabs; the page grid on
// the left; the tools on the right with Outs under them. Every change can be undone; each binder saves
// itself (its .instabinder working file, through PhotoLab) a moment after every change.

import AppKit

final class IBFlippedView: NSView {
    override var isFlipped: Bool { return true }
}

/// A tools section's header: a disclosure triangle and the section's name over a divider; a click anywhere
/// on it opens or closes the section.
final class IBSectionHeader: NSView {
    var onToggle: ((Bool) -> Void)?
    private(set) var isOpen: Bool
    private let title: String

    init(title: String, open: Bool) {
        self.title = title
        self.isOpen = open
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { return true }
    override var intrinsicContentSize: NSSize { return NSSize(width: NSView.noIntrinsicMetric, height: 28) }

    override func draw(_ dirtyRect: NSRect) {
        // alpha.125: in PhotoLab's theme (sidebar, separator, text colours and font).
        IBTheme.separator.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        IBTheme.text.withAlphaComponent(0.05).setFill()
        NSRect(x: 0, y: 1, width: bounds.width, height: bounds.height - 1).fill()
        let tri = NSBezierPath()
        let cx: CGFloat = 10, cy = bounds.midY
        if isOpen {
            tri.move(to: NSPoint(x: cx - 4, y: cy - 2)); tri.line(to: NSPoint(x: cx + 4, y: cy - 2)); tri.line(to: NSPoint(x: cx, y: cy + 3))
        } else {
            tri.move(to: NSPoint(x: cx - 2, y: cy - 4)); tri.line(to: NSPoint(x: cx + 3, y: cy)); tri.line(to: NSPoint(x: cx - 2, y: cy + 4))
        }
        tri.close()
        IBTheme.secondaryText.setFill()
        tri.fill()
        let a: [NSAttributedString.Key: Any] = [.font: IBTheme.font(IBTheme.scaled(12), bold: true), .foregroundColor: IBTheme.text]
        let h = (title as NSString).size(withAttributes: a).height
        (title as NSString).draw(at: NSPoint(x: 22, y: (bounds.height - h) / 2), withAttributes: a)
    }

    override func mouseDown(with event: NSEvent) {
        isOpen.toggle()
        needsDisplay = true
        onToggle?(isOpen)
    }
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
    // alpha.120: shared binders (IBShare.swift)
    var share: IBShare?
    var readOnly: String?                // why it can't be changed now (nil: it can)
    var frozen: (state: IBState, settings: IBSettings)?
    var knownSaves = Set<String>()       // save stamps this Mac knows (its own, read, heard from the writer)
    var lastSaveID = ""
    var editingOnDisk: [String: Any]?    // the "editing" stamp the file had when opened
    var labNote: String?                 // lab network off / not answering
    var shareTimer: Timer?
    var hereTimer: Timer?
    var controlLock = false              // read only because another Mac took control (alpha.128)
    // alpha.133: Live Binder
    var live: IBLiveConfig?
    var liveRecords: [String: IBLiveRecord] = [:]      // page id -> its exported PDF
    var liveWatcher: IBLiveWatcher?
    var liveInFlight = Set<String>()                    // pages whose PDF InDesign is making now
    var liveForced = Set<String>()                      // pages whose picture changed on disk (exported again on Apply)
    var liveNote = ""
    var liveExported = 0
    // alpha.142 (user): the combined InDesign + PDF of the whole binder, rebuilt as it goes
    var liveCombinedTimer: Timer?
    var liveCombinedAt: Date?
    // alpha.166 (user): the combined PDF + IDML are made without InDesign (they never hold up a page's export)
    var liveCombining = false
    var liveCombineAgain = false
    var liveCombineWaiters: [(String?, String?, String) -> Void] = []
    var liveIDMLFolder: Bool?            // the hidden folder for the pages' IDMLs: made (true), could not be made (false)
    // alpha.142 (user): Resume - the source's pictures Live Binder has seen (so the ones that arrive while the binder
    // is closed can be told apart), and whether it was watching when saved
    var liveKnown = Set<String>()
    var liveWasRunning = false
    var liveJSON: [String: Any]? {
        guard let c = live else { return nil }
        var known = liveKnown
        if let w = liveWatcher { known.formUnion(w.known) }
        let running = liveWatcher.map { $0.state != .stopped } ?? false
        return ["config": c.json, "records": liveRecords.mapValues { $0.json }, "known": Array(known).sorted(), "running": running]
    }
    /// May this Mac write the file (as its writer)? Not while read only - unless only because another Mac took
    /// control: the writer still saves that Mac's changes.
    var writable: Bool { return readOnly == nil || controlLock }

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
    private let tabs = IBTabStrip(frame: NSRect(x: 0, y: 0, width: 400, height: 24))   // alpha.125: PhotoLab's tab chips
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
    /// alpha.165 (user): caption presets (IBCaptionPresets.swift) - the lab's own, as PhotoLab last said.
    private let captionPresetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var ownCaptionPresets: [IBCaptionPreset] = []
    private static let managePresetsItem = "ib.manageCaptionPresets"
    private static let noPresetItem = "ib.noCaptionPreset"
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
    
    private let shelf = IBLayoutShelf(frame: NSRect(x: 0, y: 0, width: 340, height: 150))
    // alpha.115
    private let search = NSSearchField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    private let searchCount = NSTextField(labelWithString: "")
    private let stayOnTop = NSButton(checkboxWithTitle: "Stay on top", target: nil, action: nil)
    /// alpha.128 (user): only this Mac changes a shared binder until it is unticked.
    fileprivate let takeControl = NSButton(checkboxWithTitle: "Take control", target: nil, action: nil)
    private var sectionOpen: [String: Bool] = [:]
    private var exportJobs: [IBExportJob] = []
    private let queueStack = NSStackView()
    // alpha.117: numbered custom captions, Placeholders and Markers, the picture a right-click was on
    private let numberedStack = NSStackView()
    // alpha.128: a custom caption per photo (per page)
    private let shotCheck = NSButton(checkboxWithTitle: "Each photo has a custom caption", target: nil, action: nil)
    private let shotStack = NSStackView()
    private var shotViews: [(path: String, text: NSTextView)] = []
    private var shotShown: [String] = []
    private var numberedViews: [(n: Int, text: NSTextView, align: NSPopUpButton, style: NSPopUpButton)] = []
    private var numberedShown: [CGRect] = []
    private let markText = NSTextField(string: "")
    private let markSwatches = IBSwatchRow()
    private let markShape = NSSegmentedControl(labels: ["Horizontal", "Vertical"], trackingMode: .selectOne, target: nil, action: nil)
    private let placeholderTile = IBNewTile(kind: "placeholder")
    private let markerTile = IBNewTile(kind: "marker")
    private var menuPicture: String?

    private var renderCache: [String: String] = [:]
    private var renderPending: [String: (path: String, text: String, seq: Int, steps: [IBCaptionStep])] = [:]
    private var renderScheduled = false
    private var editRegistered = false
    /// alpha.120: what a running text edit's Undo goes back from (updated as the edit goes on).
    private var editAfter: IBUndoBox?
    /// alpha.120: a change that came from another Mac (or a reverted one) is being shown: not sent, not undoable.
    fileprivate var applyingRemote = false
    private var redrawScheduled = false
    private var fontsReady = false
    private var watched = Set<String>()
    private var lastSearch = ""
    private var watchScheduled = false
    private let saveQueue = DispatchQueue(label: "instabinder.save")
    // alpha.133: Live Binder and the export progress bar
    // alpha.135 (user): the top bar's buttons in one row at the right, outlined: New, Live, Open, Close (Apply before them)
    private let newButton = IBOutlineButton.make(IBTopBar.titles[0], nil, nil)
    private let liveButton = IBOutlineButton.make(IBTopBar.titles[1], nil, nil)
    private let openButton = IBOutlineButton.make(IBTopBar.titles[2], nil, nil)
    private let closeButton = IBOutlineButton.make(IBTopBar.titles[3], nil, nil)
    private let applyButton = IBOutlineButton.make("Apply", nil, nil)
    private var topBar: NSView?
    private let liveBar = IBBar(frame: NSRect(x: 0, y: 0, width: 400, height: 32), line: .bottom)
    private let liveStartB = IBOutlineButton.make("Start", nil, nil)
    private let livePauseB = IBOutlineButton.make("Pause", nil, nil)
    private let liveStopB = IBOutlineButton.make("Stop", nil, nil)
    private let liveSettingsB = IBOutlineButton.make("Settings\u{2026}", nil, nil)
    private let liveMakeB = IBOutlineButton.make("Make Combined Binder", nil, nil)
    private let liveLabel = NSTextField(labelWithString: "")
    private var leftPane: NSView?
    private var mainScrollView: NSScrollView?
    private let exportProgress = IBProgressView(frame: NSRect(x: 12, y: 5, width: 380, height: 20))   // alpha.135: drawn by InstaBinder
    private let panelProgress = IBProgressView(frame: NSRect(x: 0, y: 0, width: 300, height: 20))     // the same in the Export section
    private var progressTimer: Timer?
    private var lastFinished: (text: String, at: Date)?     // alpha.135: the bar stays a moment at 100 % (a short export is seen too)
    private var liveTimer: Timer?

    var binderID: String { return doc.id }
    var settings: IBSettings { return doc.settings }
    var turns: [String: Int] { return docs.isEmpty ? [:] : doc.state.turns }
    var highlights: [String: IBHighlight] { return docs.isEmpty ? [:] : doc.state.highlights }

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
        let top = IBBar(frame: NSRect(x: 0, y: H - 40, width: W, height: 40), line: .bottom)   // alpha.125: PhotoLab's bars
        top.autoresizingMask = [.width, .minYMargin]
        tabs.target = self
        tabs.action = #selector(tabChosen(_:))
        tabs.frame = NSRect(x: 12, y: 8, width: W - 680, height: 24)
        tabs.autoresizingMask = [.width]
        top.addSubview(tabs)
        tabs.closeAction = #selector(tabCloseClicked(_:))
        for (b, a, tip) in [(newButton, #selector(newBinder(_:)), "A new, empty binder in a new tab"),
                            (liveButton, #selector(liveSettings(_:)), "Watch a folder: each new picture becomes a page and its PDF is exported at once"),
                            (openButton, #selector(openBinder(_:)), "Open a binder (.instabinder, or one made in InDesign)"),
                            (closeButton, #selector(closeBinder(_:)), "Close this binder (it is saved first)"),
                            (applyButton, #selector(liveApply(_:)), "Export new PDFs of the edited pages (_R, _RA \u{2026}); the PDFs they replace go into z_Previous Versions")]
            as [(IBOutlineButton, Selector, String)] {
            b.target = self
            b.action = a
            b.toolTip = tip
            b.autoresizingMask = [.minXMargin]
            top.addSubview(b)
        }
        applyButton.isHidden = true
        topBar = top
        layoutTopBar()
        content.addSubview(top)

        // Status bar
        let status = IBBar(frame: NSRect(x: 0, y: 0, width: W, height: 30), line: .top)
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
        stayOnTop.frame = NSRect(x: W - 760, y: 5, width: 110, height: 20)
        stayOnTop.autoresizingMask = [.minXMargin]
        stayOnTop.target = self
        stayOnTop.action = #selector(stayOnTopChanged(_:))
        stayOnTop.state = IBStore.shared.stayOnTop ? .on : .off
        stayOnTop.toolTip = "On: InstaBinder's windows stay above every other window, other apps' too. Off: above PhotoLab's windows while PhotoLab is in front, as other plugins."
        takeControl.frame = NSRect(x: W - 905, y: 5, width: 140, height: 20)
        takeControl.autoresizingMask = [.minXMargin]
        takeControl.target = self
        takeControl.action = #selector(takeControlChanged(_:))
        takeControl.isHidden = true
        takeControl.lineBreakMode = .byTruncatingTail
        takeControl.toolTip = "A binder open on several Macs: while ticked, only this Mac can change it; the others see every change, read only. Untick to let everyone edit again."
        statusLabel.frame = NSRect(x: 12, y: 7, width: W - 925, height: 16)
        exportProgress.isHidden = true
        exportProgress.toolTip = "The export: estimated within an InDesign document from its pages and this Mac's pace"
        for v in [statusLabel, indesignLabel, pagesSize, thumbSlider, stayOnTop, takeControl, exportProgress] as [NSView] { status.addSubview(v) }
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
        let outsBox = IBBar(frame: NSRect(x: 0, y: 0, width: 380, height: 280), line: .top)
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
        let left = IBBar(frame: NSRect(x: 0, y: 0, width: W - 390, height: H - 70), line: .none)
        mainScroll.frame = NSRect(x: 0, y: 0, width: left.bounds.width, height: left.bounds.height - 34)
        mainScroll.autoresizingMask = [.width, .height]
        search.frame = NSRect(x: 10, y: left.bounds.height - 29, width: 260, height: 24)
        search.autoresizingMask = [.minYMargin]
        search.placeholderString = "Find a page (file name or caption)"
        search.target = self
        search.action = #selector(searchChanged(_:))
        search.sendsSearchStringImmediately = true
        (search.cell as? NSSearchFieldCell)?.sendsWholeSearchString = false
        let prevB = NSButton(title: "\u{25C0}", target: self, action: #selector(searchPrev(_:)))
        let nextB = NSButton(title: "\u{25B6}", target: self, action: #selector(searchNext(_:)))
        for (i, b) in [prevB, nextB].enumerated() {
            b.bezelStyle = .rounded
            b.frame = NSRect(x: 276 + CGFloat(i) * 36, y: left.bounds.height - 31, width: 34, height: 28)
            b.autoresizingMask = [.minYMargin]
            b.toolTip = i == 0 ? "Previous page with a match" : "Next page with a match (Return in the search field)"
            left.addSubview(b)
        }
        searchCount.frame = NSRect(x: 352, y: left.bounds.height - 25, width: 200, height: 16)
        searchCount.autoresizingMask = [.minYMargin]
        searchCount.textColor = .secondaryLabelColor
        left.addSubview(search)
        left.addSubview(searchCount)
        left.addSubview(mainScroll)
        // alpha.133 (user): Live Binder's bar under the search bar (shown once a source and destination are set)
        liveBar.frame = NSRect(x: 0, y: left.bounds.height - 34 - 34, width: left.bounds.width, height: 34)
        liveBar.autoresizingMask = [.width, .minYMargin]
        var lx: CGFloat = 10
        liveMakeB.toolTip = "The combined PDF and IDML (kept up to date without InDesign) brought up to date now, and the InDesign file made from the IDML"
        for (b, a) in [(liveStartB, #selector(liveStart(_:))), (livePauseB, #selector(livePause(_:))), (liveStopB, #selector(liveStop(_:))),
                       (liveSettingsB, #selector(liveSettings(_:))), (liveMakeB, #selector(liveMake(_:)))] as [(IBOutlineButton, Selector)] {
            b.target = self
            b.action = a
            let w = max(78, b.fittingWidth)
            b.frame = NSRect(x: lx, y: 5, width: w, height: 24)
            liveBar.addSubview(b)
            lx += w + 6
        }
        liveLabel.frame = NSRect(x: lx + 8, y: 9, width: left.bounds.width - lx - 18, height: 16)
        liveLabel.autoresizingMask = [.width]
        liveLabel.font = NSFont.systemFont(ofSize: 11)
        liveLabel.lineBreakMode = .byTruncatingMiddle
        liveBar.addSubview(liveLabel)
        liveBar.isHidden = true
        left.addSubview(liveBar)
        leftPane = left
        mainScrollView = mainScroll
        split.addSubview(left)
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
        w.acceptsMouseMovedEvents = true
        PluginKit.levelFor = { win in
            let mine = win === IBWindowController.shared.window || win.title.hasPrefix("Crop") || win.title.hasPrefix("Page ") || win.title == "Spelling"
            // alpha.117 (user: "ineffectual"): off used to keep PhotoLab's usual rule (above PhotoLab's windows while
            // PhotoLab is in front), so switching it changed nothing over PhotoLab. Off is now an ordinary window.
            guard mine else { return nil }
            return IBStore.shared.stayOnTop ? .floating : .normal
        }
        w.setFrameAutosaveName("InstaBinderWindow")
        if !w.setFrameUsingName("InstaBinderWindow") { w.center() }

        IBPictures.shared.onLoaded = { [weak self] _ in self?.scheduleRedraw() }
        PluginKit.shared.onNotice = { [weak self] method, params in
            if method == "files.changed" { self?.filesChanged(params["files"] as? [String] ?? [], checked: false) }
            if method == "room.members" || method == "room.msg" { self?.shareNotice(method, params) }
            if method == "lab.shared.changed", (params["collection"] as? String) == IBCaptionPresets.collection { self?.loadCaptionPresets() }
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
        // alpha.125 (user): PhotoLab's theme on the whole window, now and whenever PhotoLab's theme changes.
        applyTheme()
        NotificationCenter.default.addObserver(forName: PluginKit.themeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyTheme()
        }
        startBackgroundWork()
    }

    private func applyTheme() {
        guard let w = window, let content = w.contentView else { return }
        w.backgroundColor = IBTheme.sidebar
        IBTheme.apply(to: content)
        layoutTopBar()                      // the titles' widths in the theme's font
        mainGrid.needsDisplay = true
        outsGrid.needsDisplay = true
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
            DispatchQueue.main.async { self?.loadCaptionPresets() }
        }
    }

    // MARK: The tools pane

    private func label(_ s: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? NSFont.boldSystemFont(ofSize: 12) : NSFont.systemFont(ofSize: 11)
        if !bold { l.textColor = .secondaryLabelColor }
        // alpha.115 (user): a long text never widens the tools pane - it is cut short (full text as tooltip)
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        l.toolTip = s
        return l
    }

    /// A tools section (alpha.115, user: like Camera Raw's panels): a header that opens and closes it, and its
    /// contents. Closed by default; each section's state is remembered on this Mac.
    /// `fullWidth`: views as wide as the section (text boxes, the shelf, the queue).
    private func section(_ title: String, _ views: [NSView], fullWidth: [NSView] = []) -> NSStackView {
        let content = NSStackView(views: views)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 10, right: 0)
        content.setClippingResistancePriority(.defaultLow, for: .horizontal)
        content.translatesAutoresizingMaskIntoConstraints = false
        for v in fullWidth {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        let open = IBStore.shared.openSections[title] ?? false
        let header = IBSectionHeader(title: title, open: open)
        let sec = NSStackView(views: [header])
        sec.orientation = .vertical
        sec.alignment = .leading
        sec.spacing = 0
        sec.setClippingResistancePriority(.defaultLow, for: .horizontal)
        header.widthAnchor.constraint(equalTo: sec.widthAnchor).isActive = true
        func show(_ on: Bool) {
            if on {
                sec.addArrangedSubview(content)
                content.widthAnchor.constraint(equalTo: sec.widthAnchor).isActive = true
            } else {
                sec.removeArrangedSubview(content)
                content.removeFromSuperview()
            }
        }
        if open { show(true) }
        header.onToggle = { isOpen in
            show(isOpen)
            IBStore.shared.openSections[title] = isOpen
            IBStore.shared.saveSettings()
        }
        return sec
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
        r.setClippingResistancePriority(.defaultLow, for: .horizontal)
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

        captionPresetPopup.target = self
        captionPresetPopup.action = #selector(captionPresetChosen(_:))
        captionPresetPopup.toolTip = "Caption presets: pick one to fill the global caption. Manage Presets\u{2026} makes your own (a text with variables, then find and replace steps); they are the same on every Mac of the lab network."
        captionPresetPopup.translatesAutoresizingMaskIntoConstraints = false
        captionPresetPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        captionPresetPopup.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 250), for: .horizontal)
        fillCaptionPresets()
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
        pageLabel.lineBreakMode = .byTruncatingMiddle
        pageLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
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
        setUpExportControls()

        panelProgress.translatesAutoresizingMaskIntoConstraints = false
        panelProgress.heightAnchor.constraint(equalToConstant: 20).isActive = true
        panelProgress.isHidden = true
        queueStack.orientation = .vertical
        queueStack.alignment = .leading
        queueStack.spacing = 2
        let clearB = button("Clear Finished", #selector(clearFinishedJobs(_:)))
        shotStack.orientation = .vertical
        shotStack.alignment = .leading
        shotStack.spacing = 6
        shotStack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        shotCheck.target = self
        shotCheck.action = #selector(shotCheckChanged(_:))
        shotCheck.toolTip = "Pages of 2 to 4 pictures: a caption under each picture (in the custom caption's alignment and style); the pictures make room for it. Turning it on or off resets the page's crops."
        numberedStack.orientation = .vertical
        numberedStack.alignment = .leading
        numberedStack.spacing = 6
        numberedStack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        // Placeholders and Markers (alpha.117, user)
        let st = IBStore.shared
        markText.stringValue = st.markText
        markText.placeholderString = "Text (e.g. Detail shot to come)"
        markText.target = self; markText.action = #selector(markChanged(_:))
        markText.cell?.sendsActionOnEndEditing = true
        markText.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        markSwatches.selected = st.markColor
        markSwatches.onChange = { [weak self] _ in self?.markChanged(nil) }
        markShape.selectedSegment = st.markVertical ? 1 : 0
        markShape.target = self; markShape.action = #selector(markChanged(_:))
        placeholderTile.payload = { [weak self] in self?.newMark("placeholder") }
        markerTile.payload = { [weak self] in self?.newMark("marker") }
        refreshMarkTiles()
        let captions = section("Captions", [
            row([label("Global Caption", bold: true), captionPresetPopup, variables]),
            gsv,
            row([fontPopup, sizeField, label("pt"), stylePopup], spacing: 6),
            row([label("Page", bold: true), pageLabel]),
            overrideCheck,
            osv,
            row([label("Custom Caption", bold: true), newLineCheck]),
            row([alignPopup, customStylePopup], spacing: 6),
            csv,
            shotCheck,
            shotStack,
            numberedStack,
            row([button("Check Spelling\u{2026}", #selector(openSpelling(_:))), label("every caption, American English")]),
        ], fullWidth: [gsv, osv, csv, shotStack, numberedStack])
        // alpha.118 (user): the two boxes named underneath, a line between them; the explanations wrap
        let intro = IBWrapLabel("Type a text, pick a colour, then drag a box into the binder.")
        let explain = IBWrapLabel("Placeholder: a picture still to come - zones, splits, exported with its text; drop a picture on it to replace it. Marker: goes between pages to mark a spot; not exported, not counted.")
        func tileColumn(_ t: IBNewTile, _ name: String) -> NSStackView {
            let l = NSTextField(labelWithString: name)
            l.font = NSFont.boldSystemFont(ofSize: 11)
            let c = NSStackView(views: [t, l])
            c.orientation = .vertical
            c.alignment = .centerX
            c.spacing = 2
            return c
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 90).isActive = true
        let markSection = section("Placeholders and Markers", [
            intro,
            markText,
            markSwatches,
            row([label("Placeholder shape"), markShape], spacing: 6),
            row([tileColumn(placeholderTile, "Placeholder"), divider, tileColumn(markerTile, "Marker")], spacing: 12),
            explain,
        ], fullWidth: [markText, intro, explain])
        let layoutSection = section("Layout", [
            row([label("Pictures of the selected pages"), fitPopup]),
            label("Spacing and Margins (inches)", bold: true),
            row([label("Gap"), inchField(gapField), label("Margins"), inchField(marginField)], spacing: 6),
            row([label("Caption space"), inchField(captionField)], spacing: 6),
            holeCheck,
            rotateCheck,
            row([label("Single pictures"), singleFitPopup, label("Several"), multiFitPopup], spacing: 6),
            row([button("Crop Tool\u{2026}", #selector(openCrop(_:))), label("the selected pages (also: right-click > Crop)")]),
        ])
        let customSection = section("Custom Layouts", [
            label("Drag a layout into the binder. Drop .indd / .idml files here to import them."),
            shelfScroll,
        ], fullWidth: [shelfScroll])
        let presetSection = section("Presets", [
            row([presets, label("all settings of this binder: save, recall, use for new binders")]),
        ])
        let exportSection = section("Export", [
            row([label("InDesign"), indesignPopup]),
            row([label("PDF preset"), pdfPresetPopup], spacing: 6),
            row([label("View PDF preset"), viewPresetPopup], spacing: 6),
            row([button("View PDF Settings\u{2026}", #selector(showPresetSettings(_:))), button("Import .joboptions\u{2026}", #selector(importJobOptions(_:)))], spacing: 6),
            row([inddCheck, idmlCheck, pdfCheck, viewCheck], spacing: 10),
            exportButtons[0], exportButtons[1], exportButtons[2],
            row([label("File Name"), nameField], spacing: 6),
            row([label("Export Location"), button("Choose\u{2026}", #selector(chooseExportFolder(_:))), button("Clear", #selector(clearExportFolder(_:)))], spacing: 6),
            folderLabel,
            exportStatus,
            panelProgress,
            row([label("Queue", bold: true), stopButton, clearB], spacing: 8),
            queueStack,
        ], fullWidth: [folderLabel, exportStatus, panelProgress, queueStack])
        let stack = NSStackView(views: [captions, markSection, layoutSection, customSection, presetSection, exportSection])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 16, right: 12)
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: docView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
        ])
        for v in [captions, markSection, layoutSection, customSection, presetSection, exportSection] as [NSView] {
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

    /// PhotoLab's Variables menu groups (as host.template.menu gave them), for the caption presets window too.
    private(set) var variableGroups: [[String: Any]] = []

    private func fillVariables(_ groups: [[String: Any]]) {
        if !groups.isEmpty { variableGroups = groups }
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

    // MARK: Caption presets (alpha.165, user)

    /// The lab's presets from PhotoLab (off the main thread), then the dropdown and an open Manage window.
    func loadCaptionPresets() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let own = IBCaptionPresets.fetchOwn() else { return }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.ownCaptionPresets = own
                s.fillCaptionPresets()
                IBCaptionPresetsWindow.current?.reload(own)
            }
        }
    }

    private func fillCaptionPresets() {
        let p = captionPresetPopup
        p.removeAllItems()
        let s = docs.isEmpty ? IBSettings() : doc.settings
        let all = IBCaptionPresets.builtIn + ownCaptionPresets
        let current = all.first { $0.name == s.captionPreset }
        let edited = current.map { $0.start != s.globalCaption || $0.steps != s.captionSteps } ?? !s.captionPreset.isEmpty
        func add(_ title: String, _ obj: Any?) {
            p.addItem(withTitle: title)
            p.lastItem?.representedObject = obj
        }
        // The top item names what the binder uses now.
        if s.captionPreset.isEmpty {
            add(s.captionSteps.isEmpty ? "Caption Preset\u{2026}" : "Custom (\(s.captionSteps.count) steps)", nil)
        } else {
            add(s.captionPreset + (edited ? " (edited)" : ""), nil)
        }
        p.menu?.addItem(NSMenuItem.separator())
        for x in IBCaptionPresets.builtIn { add(x.name, x.id) }
        if !ownCaptionPresets.isEmpty {
            p.menu?.addItem(NSMenuItem.separator())
            for x in ownCaptionPresets { add(x.name, x.id) }
        }
        p.menu?.addItem(NSMenuItem.separator())
        if !s.captionSteps.isEmpty { add("No Preset (the caption as typed)", IBWindowController.noPresetItem) }
        add("Manage Presets\u{2026}", IBWindowController.managePresetsItem)
        for it in p.itemArray { it.toolTip = (all.first { $0.id == it.representedObject as? String })?.summary }
        p.selectItem(at: 0)
        p.toolTip = s.captionSteps.isEmpty ? "Caption presets: pick one to fill the global caption. Manage Presets\u{2026} makes your own."
            : "After the caption's variables, every page runs \(s.captionSteps.count) step\(s.captionSteps.count == 1 ? "" : "s"): "
              + s.captionSteps.map { ($0.regex ? "re " : "") + "\u{201C}\($0.find)\u{201D} \u{2192} \u{201C}\($0.replace)\u{201D}" }.joined(separator: "; ")
    }

    @objc private func captionPresetChosen(_ sender: NSPopUpButton) {
        let obj = sender.selectedItem?.representedObject as? String
        defer { fillCaptionPresets() }
        guard let id = obj, !docs.isEmpty else { return }
        if id == IBWindowController.managePresetsItem { IBCaptionPresetsWindow.show(owner: self, own: ownCaptionPresets); return }
        if id == IBWindowController.noPresetItem {
            change("No Caption Preset") { d in d.settings.captionPreset = ""; d.settings.captionSteps = [] }
            return
        }
        guard let p = (IBCaptionPresets.builtIn + ownCaptionPresets).first(where: { $0.id == id }) else { return }
        window.makeFirstResponder(nil)
        change("Caption Preset") { d in
            d.settings.globalCaption = p.start
            d.settings.captionPreset = p.name
            d.settings.captionSteps = p.steps
        }
    }

    /// The Manage window changed the lab's presets (already kept by PhotoLab).
    func captionPresetsChanged(_ own: [IBCaptionPreset]) {
        ownCaptionPresets = own
        fillCaptionPresets()
    }

    /// For the Manage window's Try: the selected page (or the first page) worked out with `preset`.
    func tryCaptionPreset(_ preset: IBCaptionPreset, done: @escaping (String) -> Void) {
        guard !docs.isEmpty else { done("Open a binder with pages to try it."); return }
        let d = doc
        let sel = mainGrid.selection
        guard let page = d.state.pages.first(where: { sel.contains($0.id) && !$0.isMarker }) ?? d.state.pages.first(where: { !$0.isMarker }),
              let path = page.images.first(where: { !IBPlaceholder.isPlaceholder($0) }) else { done("The binder has no picture to try it on."); return }
        let n = d.state.pageNumber(page.id), total = d.state.pageCount
        var s = d.settings
        s.captionSteps = preset.steps
        var p0 = page
        p0.overrideGlobal = false
        let text = IBCaptions.own(preset.start, page: p0, number: n, total: total)
        let steps = IBCaptions.steps(p0, s, number: n, total: total)
        let name = (path as NSString).lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async {
            var it: [String: Any] = ["path": path, "text": text, "seq": n]
            if !steps.isEmpty { it["steps"] = IBCaptionStep.encode(steps) }
            let r = PluginKit.shared.callAndWait("host.template.render", ["items": [it]], timeout: 60)
            let out = (r.result?["texts"] as? [String])?.first ?? ("PhotoLab did not answer: " + (r.message ?? ""))
            DispatchQueue.main.async { done("Page \(n) (\(name)):\n" + out) }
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
        refreshQueue()
        refreshTabs()
        mainGrid.reload()
        outsGrid.reload()
        refreshTools()
        refreshStatus()
        refreshLive()
        IBPreview.shared.redraw()
        if let c = window?.contentView { IBTheme.apply(to: c, onlyNew: true) }   // alpha.125: controls made since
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
        let np = d.state.pageCount, nm = d.state.pages.count - np
        var t = "\(np) page\(np == 1 ? "" : "s"), \(d.state.outs.count) in Outs" + (nm > 0 ? ", \(nm) marker\(nm == 1 ? "" : "s")" : "")
        if !d.lastError.isEmpty { t += " \u{2014} " + d.lastError }
        else if let p = d.savePath { t += " \u{2014} " + (d.dirty || d.saving ? "saving\u{2026}" : "saved as " + IBNames.base(p)) }
        else if !d.state.pages.isEmpty || !d.state.outs.isEmpty { t += " \u{2014} saved next to its pictures in a moment" }
        // alpha.120: shared with other Macs / read only / lab network off
        var warn = !d.lastError.isEmpty
        if let r = d.readOnly { t = r + " \u{2014} " + t; warn = true }
        else if let sh = d.share, sh.isShared {
            let names = sh.others.map { $0.name }.joined(separator: ", ")
            t += " \u{2014} shared with " + names + (sh.isWriter ? " (this Mac saves it)" : " (" + (sh.writer?.name ?? "") + " saves it)")
            if sh.control?.id == sh.me.id { t += " \u{2014} you have control" }
        } else if let n = d.labNote { t += " \u{2014} " + n }
        // the Take control box: only on a shared binder
        let shr = d.share
        takeControl.isHidden = !(shr?.isShared ?? false)
        if let r = shr {
            let mine = r.control?.id == r.me.id
            takeControl.state = mine ? .on : .off
            takeControl.isEnabled = r.control == nil || mine
            takeControl.title = r.control != nil && !mine ? (r.control?.name ?? "") + " has control" : "Take control"
        }
        statusLabel.stringValue = t
        statusLabel.toolTip = t
        statusLabel.textColor = warn ? .systemRed : .labelColor
    }

    private func set(_ tv: NSTextView, _ s: String) { if tv.string != s { tv.string = s } }

    private func refreshTools() {
        let s = doc.settings
        set(globalText, s.globalCaption)
        fillCaptionPresets()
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
        let shotPages = sel.filter { $0.canShotCaption }
        shotCheck.isEnabled = !shotPages.isEmpty
        shotCheck.state = shotPages.first?.shotCaptions == true ? .on : .off
        customText.isEditable = on
        guard let p = sel.first else {
            pageLabel.stringValue = "No page selected"
            set(overrideText, ""); set(customText, "")
            overrideText.isEditable = false
            refreshNumbered()
            refreshShots()
            return
        }
        pageLabel.stringValue = sel.count == 1 ? (p.marker.map { "Marker: " + $0.text } ?? (p.images.count == 1 ? IBPlaceholder.displayName(p.images[0]) : "\(p.images.count) pictures"))
            : "\(sel.count) pages (changes apply to all)"
        let gone = sel.flatMap { $0.images }.filter { IBPictures.shared.isMissing($0) }
        if let g = gone.first {
            pageLabel.stringValue = "Missing: \(IBNames.base(g)) (was in \(IBNames.base(IBNames.folder(g))))" + (gone.count > 1 ? " and \(gone.count - 1) more" : "") + " \u{2014} right-click > Relink"
        }
        overrideCheck.state = p.overrideGlobal ? .on : .off
        overrideText.isEditable = p.overrideGlobal
        set(overrideText, p.overrideGlobal ? p.global : IBCaptions.own(doc.settings.globalCaption, page: p, number: pageNumber(p), total: doc.state.pageCount))
        newLineCheck.state = p.customNewLine ? .on : .off
        alignPopup.selectItem(at: IBAlign.all.firstIndex(of: p.customAlign) ?? 0)
        customStylePopup.selectItem(at: IBStyle.all.firstIndex(of: p.customStyle) ?? 0)
        set(customText, p.custom)
        fitPopup.selectItem(at: p.fit == "fit" ? 1 : (p.fit == "fill" ? 2 : 0))
        refreshNumbered()
        refreshShots()
    }

    /// alpha.128: one caption field per photo of the selected page (one page selected, "each photo has a custom caption").
    private func refreshShots() {
        let sel = selectedPages
        var want: [String] = []
        if sel.count == 1, let p = sel.first, p.hasShotCaptions { want = p.images }
        if want != shotShown {
            shotShown = want
            for v in shotStack.arrangedSubviews { shotStack.removeArrangedSubview(v); v.removeFromSuperview() }
            shotViews = []
            for (k, path) in want.enumerated() {
                let (sv, tv) = textBox(36)
                let l = label("Photo \(k + 1): " + IBPlaceholder.displayName(path), bold: true)
                l.lineBreakMode = .byTruncatingMiddle
                l.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
                shotStack.addArrangedSubview(l)
                shotStack.addArrangedSubview(sv)
                sv.widthAnchor.constraint(equalTo: shotStack.widthAnchor).isActive = true
                shotViews.append((path, tv))
            }
        }
        guard let p = sel.first else { return }
        for v in shotViews { set(v.text, p.shots[v.path] ?? "") }
    }

    @objc private func shotCheckChanged(_ sender: Any?) {
        let on = shotCheck.state == .on
        let ids = selectedPages.filter { $0.canShotCaption }.map { $0.id }
        if ids.isEmpty { return }
        change(on ? "Caption Each Photo" : "One Custom Caption") { d in
            for id in ids {
                d.state.update(id) { q in
                    if q.shotCaptions != on { q.shotCaptions = on; q.crops = [:] }      // the frames change: crops start over
                }
            }
        }
        refreshPageTools()
    }

    /// alpha.117: one field (text, alignment, style) per numbered custom caption of the selected custom layout
    /// page(s) - shown when every selected page has the same numbered boxes.
    private func refreshNumbered() {
        let sel = selectedPages
        var want: [CGRect] = []
        if let first = sel.first?.customRef?.numbered, !first.isEmpty, sel.allSatisfy({ $0.customRef?.numbered == first }) { want = first }
        if want != numberedShown {
            numberedShown = want
            for v in numberedStack.arrangedSubviews { numberedStack.removeArrangedSubview(v); v.removeFromSuperview() }
            numberedViews = []
            for (k, r) in want.enumerated() where r != .zero {
                let (sv, tv) = textBox(36)
                let al = NSPopUpButton(frame: .zero, pullsDown: false)
                al.addItems(withTitles: IBAlign.all.map { $0.title })
                al.target = self; al.action = #selector(numberedControlChanged(_:))
                let sty = NSPopUpButton(frame: .zero, pullsDown: false)
                sty.addItems(withTitles: IBStyle.all.map { $0.title })
                sty.target = self; sty.action = #selector(numberedControlChanged(_:))
                numberedStack.addArrangedSubview(row([label("Custom Caption \(k + 1)", bold: true), al, sty], spacing: 6))
                numberedStack.addArrangedSubview(sv)
                sv.widthAnchor.constraint(equalTo: numberedStack.widthAnchor).isActive = true
                numberedViews.append((k, tv, al, sty))
            }
        }
        guard let p = sel.first else { return }
        for v in numberedViews {
            let ct = v.n < p.customs.count ? p.customs[v.n] : IBCustomText()
            set(v.text, ct.text)
            v.align.selectItem(at: IBAlign.all.firstIndex(of: ct.align) ?? 0)
            v.style.selectItem(at: IBStyle.all.firstIndex(of: ct.style) ?? 0)
        }
    }

    @objc private func numberedControlChanged(_ sender: NSPopUpButton) {
        guard let v = numberedViews.first(where: { $0.align === sender || $0.style === sender }) else { return }
        let al = IBAlign.all[max(0, v.align.indexOfSelectedItem)], st = IBStyle.all[max(0, v.style.indexOfSelectedItem)]
        let k = v.n
        editSelected("Change Custom Caption \(k + 1)") { p in
            if k < p.customs.count { p.customs[k].align = al; p.customs[k].style = st }
        }
    }

    private func format(_ v: CGFloat) -> String {
        let r = (Double(v) * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    private func inches(_ pt: CGFloat) -> String {
        let v = (Double(pt) / 72 * 1000).rounded() / 1000
        return String(v)
    }

    /// The page's number in the exported binder (markers are not counted).
    private func pageNumber(_ p: IBPage) -> Int { return doc.state.pageNumber(p.id) }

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

    @discardableResult
    private func registerUndo(_ d: IBDoc, _ before: Snapshot, _ name: String) -> IBUndoBox {
        let after = IBUndoBox(d.state, d.settings)
        d.undo.registerUndo(withTarget: self) { me in
            let now: Snapshot = (d.state, d.settings)
            if d.share?.isShared == true {
                // alpha.120: a shared binder - Undo takes back this Mac's change only; what other Macs changed
                // since stays (and where they changed the same thing, theirs stays)
                var c: [[String]] = []
                let m = IBMerge.merge(base: me.shareContent(d, state: after.state, settings: after.settings), mine: me.shareContent(d),
                                      theirs: me.shareContent(d, state: before.state, settings: before.settings), conflicts: &c)
                if let j = m as? [String: Any], let f = IBBinderFile(json: j) { d.state = f.state; d.settings = f.settings }
                if !c.isEmpty { d.lastError = "Part of it was changed on another Mac meanwhile and was kept." }
            } else {
                d.state = before.state
                d.settings = before.settings
            }
            me.registerUndo(d, now, name)
            me.changed(d, tools: true)
        }
        d.undo.setActionName(name)
        return after
    }

    /// A change to the binder, undoable as one step.
    private func change(_ name: String, tools: Bool = true, _ f: (IBDoc) -> Void) {
        let d = doc
        if let r = d.readOnly { NSSound.beep(); statusLabel.stringValue = r; return }
        let before: Snapshot = (d.state, d.settings)
        f(d)
        if d.state == before.state && d.settings == before.settings { return }
        registerUndo(d, before, name)
        changed(d, tools: tools)
    }

    private func changed(_ d: IBDoc, tools tools0: Bool) {
        var local = !applyingRemote, tools = tools0
        if local, d.readOnly != nil, let fz = d.frozen {
            // alpha.120: read only (open on another Mac, or still joining it): the change is taken back
            d.state = fz.state
            d.settings = fz.settings
            NSSound.beep()
            local = false
            tools = true
        }
        if local { d.lastError = "" }
        if d === doc {
            mainGrid.reload()
            outsGrid.reload()
            if tools { refreshTools() }
            IBPreview.shared.redraw()
        }
        let follower = d.share.map { $0.isShared && !$0.isWriter } ?? false
        if d.writable && !follower { scheduleSave(d) }      // only the writer saves
        if local { shareLocalChange(d) }
        refreshTabs()
        refreshStatus()
        scheduleWatch()
        refreshLive()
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
        let n = doc.state.pageCount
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
            let num = numberedViews.first(where: { $0.text === tv })?.n
            let shot = shotViews.first(where: { $0.text === tv })?.path
            for id in ids {
                d.state.update(id) { p in
                    if let sp = shot { if p.images.contains(sp) { p.shots[sp] = text.isEmpty ? nil : text } }
                    else if let k = num { if k < p.customs.count { p.customs[k].text = text } }
                    else if tv === self.customText { p.custom = text } else if p.overrideGlobal { p.global = text }
                }
            }
        }
        if d.state == before.state && d.settings == before.settings { return }
        if d.readOnly == nil {
            if !editRegistered { editAfter = registerUndo(d, before, tv === globalText ? "Edit Global Caption" : "Edit Caption"); editRegistered = true }
            editAfter?.state = d.state
            editAfter?.settings = d.settings
        }
        changed(d, tools: false)
        if tv === globalText { fillCaptionPresets() }       // alpha.165: "(edited)" beside the preset's name
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if let tv = notification.object as? NSTextView, tv === globalText || tv === overrideText || tv === customText
            || numberedViews.contains(where: { $0.text === tv }) || shotViews.contains(where: { $0.text === tv }) { lastText = tv }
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

    @objc private func tabChosen(_ sender: IBTabStrip) {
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
        // alpha.136 (user): a Live Binder that made PDFs offers the combined files of the whole binder first
        if d.live != nil && !d.liveRecords.isEmpty && !askLiveCombined(d) { return }
        d.liveCombinedTimer?.invalidate()
        d.liveCombinedTimer = nil
        // alpha.142: saved while its Live Binder still runs (so reopening it offers Resume), then stopped
        if d.liveWatcher != nil { d.dirty = true }
        if d.share != nil { stopShare(d) } else if d.dirty { save(d) }
        d.liveWatcher?.stop()                // alpha.133: its Live Binder ends with it
        d.liveWatcher = nil
        docs.remove(at: current)
        if docs.isEmpty { docs.append(IBDoc(settings: IBStore.shared.defaults)) }
        switchTo(min(current, docs.count - 1))
    }

    /// alpha.118: binders double-clicked in PhotoLab or Finder (PhotoLab starts InstaBinder for them).
    func openFromHost(_ paths: [String]) { openFiles(paths) }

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
                    if !file.saveID.isEmpty { d.knownSaves.insert(file.saveID); d.lastSaveID = file.saveID }
                    d.editingOnDisk = file.editing
                    if let l = file.live {
                        d.live = IBLiveConfig(json: l["config"] as? [String: Any])
                        for (k, v) in l["records"] as? [String: Any] ?? [:] { if let r = IBLiveRecord(json: v) { d.liveRecords[k] = r } }
                        d.liveKnown = Set(l["known"] as? [String] ?? [])
                        d.liveWasRunning = (l["running"] as? Bool ?? false) && d.live != nil
                    }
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
                for d in s.docs where d.share == nil && d.savePath != nil { s.startShare(d) }
                // alpha.142 (user): a Live Binder that was watching when it was closed offers to resume
                let resumable = s.docs.filter { $0.liveWasRunning && $0.liveWatcher == nil && $0.writable }
                for d in resumable { d.liveWasRunning = false }
                if !resumable.isEmpty { DispatchQueue.main.async { for d in resumable { s.offerLiveResume(d) } } }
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

    private func save(_ d: IBDoc, wait: Bool = false, closing: Bool = false) {
        d.saveTimer?.invalidate()
        guard d.dirty else { return }
        // alpha.120: only the writer saves a shared binder; nothing saves a read-only one
        if !d.writable || (d.share.map { $0.isShared && !$0.isWriter } ?? false) { d.dirty = false; return }
        if d.state.pages.isEmpty && d.state.outs.isEmpty && d.savePath == nil { d.dirty = false; return }
        if d.saving { d.saveAgain = true; return }
        var file = IBBinderFile()
        if d.name.isEmpty { d.name = d.defaultName }
        file.name = d.name
        file.settings = d.settings
        file.state = d.state
        file.exportName = d.exportName
        file.exportFolder = d.exportFolder
        file.live = d.liveJSON
        for img in d.state.allImages { if let a = IBPictures.shared.aspect(img) { file.aspects[img] = a } }
        // alpha.120: a stamp per save, and who is writing it (cleared when the writer closes it)
        file.saveID = ibNewID()
        if !closing, let me = d.share?.me, !me.id.isEmpty { file.editing = ["id": me.id, "name": me.name, "at": Date().timeIntervalSince1970] }
        guard let data = file.data() else { return }
        let saveID = file.saveID, known = d.knownSaves, checkPath = d.savePath
        let shareFile = (d.share?.isShared ?? false) ? d.share?.file : nil
        var params: [String: Any] = ["data": data.base64EncodedString()]
        if let p = d.savePath { params["path"] = p }
        else if let folder = d.homeFolder { params["folder"] = folder; params["name"] = IBNames.safeFileName(d.name) + ".instabinder" }
        else { return }
        d.dirty = false
        d.saving = true
        let done = DispatchSemaphore(value: 0)
        saveQueue.async { [weak self] in
            // alpha.120: a save stamp this Mac never heard of: another Mac wrote the file meanwhile - not overwritten
            if let p = checkPath, let disk = FileManager.default.contents(atPath: p).flatMap({ IBBinderFile.read($0) }),
                !disk.saveID.isEmpty, !known.contains(disk.saveID) {
                DispatchQueue.main.async {
                    d.saving = false
                    d.dirty = true
                    self?.savedElsewhere(d, by: disk.editing?["name"] as? String)
                }
                done.signal()
                return
            }
            let r = PluginKit.shared.callAndWait("host.files.writeState", params, timeout: 60)
            // the other Macs learn the new stamp (one of them may write the file next)
            if r.result?["path"] != nil, let f = shareFile {
                _ = PluginKit.shared.callAndWait("host.room.send", ["file": f, "to": "", "msg": ["t": "saved", "id": saveID]], timeout: 8)
            }
            DispatchQueue.main.async {
                d.saving = false
                if let path = r.result?["path"] as? String {
                    let first = d.savePath == nil
                    d.savePath = path
                    d.lastError = ""
                    d.knownSaves.insert(saveID)
                    d.lastSaveID = saveID
                    if first { self?.startShare(d) }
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
        for d in docs {
            d.saveTimer?.invalidate()
            if d.saving { continue }          // already on its way to PhotoLab
            if d.liveWatcher != nil { d.dirty = true }      // alpha.142: Live Binder's state (Resume next time)
            // alpha.120: the writer of a shared binder clears its "editing" stamp (PhotoLab tells the other Macs it left)
            if let sh = d.share, sh.joined, sh.isWriter, d.writable { d.dirty = true; save(d, wait: true, closing: true); continue }
            if d.dirty { save(d, wait: true) }
        }
    }

    // MARK: IBGridHost

    func pages(_ list: IBList) -> [IBPage] { return docs.isEmpty ? [] : doc.state.list(list) }

    func caption(_ page: IBPage) -> NSAttributedString {
        let d = doc
        let n = pageNumber(page), total = d.state.pageCount
        var global = IBCaptions.own(IBCaptions.globalTemplate(page, d.settings), page: page, number: n, total: total)
        global = rendered(global, page: page, seq: n, steps: IBCaptions.steps(page, d.settings, number: n, total: total))
        var p = page
        if IBCaptions.hasToken(p.custom) { p.custom = rendered(IBCaptions.own(p.custom, page: page, number: n, total: total), page: page, seq: n) }
        if page.customRef?.customCaption != nil { p.custom = "" }      // a layout with its own custom caption box
        return IBRender.caption(global: global, page: p, settings: d.settings)
    }

    /// A custom layout's own custom caption box gets the custom caption alone.
    func customCaption(_ page: IBPage) -> NSAttributedString? {
        guard page.customRef?.customCaption != nil, !page.custom.isEmpty else { return nil }
        let d = doc
        let n = pageNumber(page), total = d.state.pageCount
        var p = page
        p.custom = IBCaptions.hasToken(p.custom) ? rendered(IBCaptions.own(p.custom, page: page, number: n, total: total), page: page, seq: n) : p.custom
        return IBRender.caption(global: "", page: p, settings: d.settings)
    }

    /// alpha.128: the captions under each photo (each photo's own variables), in the custom caption's style.
    func shotCaptions(_ page: IBPage) -> [NSAttributedString] {
        guard page.hasShotCaptions, !docs.isEmpty else { return [] }
        let d = doc
        let n = pageNumber(page), total = d.state.pageCount
        return page.images.map { img in
            let t = page.shots[img] ?? ""
            if t.isEmpty { return NSAttributedString() }
            var one = page
            one.images = [img]
            var p = page
            p.custom = IBCaptions.hasToken(t) ? rendered(IBCaptions.own(t, page: one, number: n, total: total), page: one, seq: n) : t
            p.customNewLine = true
            return IBRender.caption(global: "", page: p, settings: d.settings)
        }
    }

    /// alpha.117: a custom layout page's numbered custom captions, each with its own alignment and style.
    func numbered(_ page: IBPage) -> [NSAttributedString] {
        guard let ref = page.customRef, !ref.numbered.isEmpty else { return [] }
        let d = doc
        let n = pageNumber(page), total = d.state.pageCount
        return page.customs.map { ct in
            var p = page
            p.custom = IBCaptions.hasToken(ct.text) ? rendered(IBCaptions.own(ct.text, page: page, number: n, total: total), page: page, seq: n) : ct.text
            p.customNewLine = true
            p.customAlign = ct.align
            p.customStyle = ct.style
            return IBRender.caption(global: "", page: p, settings: d.settings)
        }
    }

    /// PhotoLab's variables ({headline}, {datesort}...) worked out for the page's first picture; shown as typed
    /// until PhotoLab's answer arrives.
    /// alpha.165: `steps` - the caption preset's steps for this page, run by PhotoLab after the variables.
    private func rendered(_ text: String, page: IBPage, seq: Int, steps: [IBCaptionStep] = []) -> String {
        guard IBCaptions.hasToken(text) || !steps.isEmpty, let path = page.images.first(where: { !IBPlaceholder.isPlaceholder($0) }) else { return text }
        let key = "\(path)\u{1}\(text)\u{1}\(seq)\u{1}\(IBCaptions.stepsKey(steps))"
        if let r = renderCache[key] { return r }
        if renderPending[key] == nil {
            renderPending[key] = (path, text, seq, steps)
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
        let items: [[String: Any]] = keys.map { k in
            var it: [String: Any] = ["path": batch[k]!.path, "text": batch[k]!.text, "seq": batch[k]!.seq]
            if !batch[k]!.steps.isEmpty { it["steps"] = IBCaptionStep.encode(batch[k]!.steps) }
            return it
        }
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
        case (.files(let paths), .zone(page: let page, zone: .replace(let k))):
            // alpha.117: a picture from PhotoLab in place of a placeholder or a highlighted picture
            guard let path = paths.first else { return }
            change("Replace Picture") { d in d.state.drop(.fresh(path), onto: page, zone: .replace(k)) }
            grid.select([page])
            scheduleWatch()
        case (.marker(let m), .insert(let at)):
            if grid.list != .main { NSSound.beep(); return }
            let pg = IBPage(marker: m)
            change("Add Marker") { d in d.state.insert([pg], into: .main, at: at) }
            grid.select([pg.id])
        case (.marker(let m), .zone):
            let pg = IBPage(marker: m)
            change("Add Marker") { d in d.state.insert([pg], into: .main, at: d.state.pages.count) }
            grid.select([pg.id])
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
            case .fresh(let path):
                // alpha.117: a new placeholder from the sidebar, a page of its own
                let pg = IBPage(image: path)
                change("Add Placeholder") { d in d.state.insert([pg], into: grid.list, at: at) }
                grid.select([pg.id])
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
                // alpha.128 (user): every drop arrives in alphabetical order (file name, then folder), wherever it lands
                let new = IBNames.alphabetical(pics.filter { !have.contains($0) })
                let skipped = pics.count - new.count
                if !new.isEmpty {
                    let pages = new.map { IBPage(image: $0) }
                    s.change(new.count == 1 ? "Add Picture" : "Add Pictures") { d in d.state.insert(pages, into: list, at: index) }
                    // alpha.115 (user): the first pictures give the binder its File Name (the job's name), editable
                    if have.isEmpty && target.exportName.isEmpty {
                        target.exportName = target.defaultName
                        s.refreshExportTools()
                        s.scheduleSave(target)
                    }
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
        sendPresence(doc)
    }

    func gridPreview(_ grid: IBGridView) { IBPreview.shared.show(from: grid, host: self) }

    func gridDelete(_ grid: IBGridView) {
        let ids = grid.selectedIDsInOrder
        if ids.isEmpty { return }
        // alpha.117/118: markers and placeholders are removed (nothing to keep); pages with pictures go to Outs
        var probe = doc.state
        let r = probe.delete(ids, from: grid.list)
        if r.removed == 0 && r.toOuts == 0 { NSSound.beep(); return }
        let list = grid.list
        change(r.toOuts == 0 ? "Delete" : (r.toOuts == 1 ? "Move Page to Outs" : "Move Pages to Outs")) { d in d.state.delete(ids, from: list) }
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
        // alpha.117: Highlight... / Remove Highlight for the picture right-clicked
        menuPicture = nil
        if let rc = grid.rightClick, let k = rc.picture, let pg = grid.pages.first(where: { $0.id == rc.page }), k >= 0, k < pg.images.count {
            menuPicture = pg.images[k]
        }
        let hl = menuPicture.flatMap { doc.state.highlights[$0] }
        add("Preview (Space)", #selector(menuPreview(_:)))
        add("Crop\u{2026}", #selector(openCrop(_:)))
        // alpha.122 (user): Edit opens the pictures in Photoshop (else the Mac's editor for them); with Option
        // held the item reads Edit With... and asks for the application.
        let editable = !editTargets().isEmpty
        add("Edit", #selector(menuEdit(_:)), editable)
        let other = NSMenuItem(title: "Edit With\u{2026}", action: #selector(menuEditWith(_:)), keyEquivalent: "")
        other.target = self
        other.isEnabled = editable
        other.isAlternate = true
        other.keyEquivalentModifierMask = [.option]
        m.addItem(other)
        m.addItem(NSMenuItem.separator())
        add("Break Up", #selector(menuBreakUp(_:)), sel.contains { $0.images.count > 1 })
        add("Relink\u{2026}", #selector(menuRelink(_:)), sel.contains { $0.images.contains { IBPictures.shared.isMissing($0) } })
        add(grid.list == .main ? "Move to Outs" : "Move to the Binder", #selector(menuMoveOther(_:)))
        m.addItem(NSMenuItem.separator())
        add("Pictures: As the Binder Is Set", #selector(menuFitDefault(_:)))
        add("Pictures: Fit", #selector(menuFit(_:)))
        add("Pictures: Fill", #selector(menuFill(_:)))
        m.addItem(NSMenuItem.separator())
        add(hl == nil ? "Highlight\u{2026}" : "Change Highlight\u{2026}", #selector(menuHighlight(_:)), menuPicture != nil)
        add("Remove Highlight", #selector(menuRemoveHighlight(_:)), hl != nil)
        return m
    }

    @objc private func menuPreview(_ s: Any?) { if let g = activeGrid { gridPreview(g) } }

    // MARK: Edit (alpha.122, user)

    /// What Edit opens: the picture right-clicked, else every picture on the selected pages (placeholders
    /// and missing pictures left out), each once, in binder order.
    private func editTargets() -> [String] {
        let picked = menuPicture.map { [$0] } ?? selectedPages.flatMap { $0.images }
        var seen = Set<String>()
        return picked.filter { !IBPlaceholder.isPlaceholder($0) && !IBPictures.shared.isMissing($0) && seen.insert($0).inserted }
    }

    @objc private func menuEdit(_ s: Any?) {
        let paths = editTargets()
        guard let first = paths.first else { NSSound.beep(); return }
        guard let app = IBEdit.editor(for: first) else {
            statusLabel.stringValue = "No application on this Mac edits \((first as NSString).pathExtension.uppercased()) pictures. Hold Option and choose Edit With\u{2026}"
            return
        }
        openForEditing(paths, app: app)
    }

    @objc private func menuEditWith(_ s: Any?) {
        let paths = editTargets()
        guard !paths.isEmpty else { NSSound.beep(); return }
        let chosen = PluginKit.shared.choose(["title": "Edit With", "prompt": "Edit",
                                              "message": "The application to edit \(paths.count == 1 ? "\u{201C}\(IBNames.base(paths[0]))\u{201D}" : "\(paths.count) pictures") with",
                                              "files": true, "folders": false, "types": ["app"], "start": "/Applications"])
        guard let app = chosen.first else { return }
        openForEditing(paths, app: app)
    }

    private func openForEditing(_ paths: [String], app: String) {
        let name = (IBNames.base(app) as NSString).deletingPathExtension
        if IBEdit.open(paths, app: app) {
            statusLabel.stringValue = paths.count == 1 ? "\u{201C}\(IBNames.base(paths[0]))\u{201D} opened in \(name)." : "\(paths.count) pictures opened in \(name)."
        } else {
            statusLabel.stringValue = "\(name) could not open \(paths.count == 1 ? "the picture" : "the pictures"). Nothing was changed."
        }
    }

    /// alpha.117 (user): a highlight on the right-clicked picture: its colour and text (the last ones are offered,
    /// remembered after a restart too).
    @objc private func menuHighlight(_ s: Any?) {
        guard let path = menuPicture else { return }
        let old = doc.state.highlights[path]
        let st = IBStore.shared
        let a = PluginAlert()
        a.messageText = "Highlight \u{201C}\(IBPlaceholder.displayName(path))\u{201D}"
        a.informativeText = "A thick edge, a see-through wash of the colour and the text over the picture, in the binder and in the export. Dropping a picture on it replaces it (the old one goes to Outs)."
        // alpha.118 (user): a text box of several lines (Return starts a new line)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 136))
        let sv = NSScrollView(frame: NSRect(x: 0, y: 36, width: 340, height: 96))
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        let f = NSTextView(frame: NSRect(x: 0, y: 0, width: 336, height: 96))
        f.isRichText = false
        f.font = NSFont.systemFont(ofSize: 13)
        f.minSize = NSSize(width: 0, height: 96)
        f.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        f.isVerticallyResizable = true
        f.autoresizingMask = [.width]
        f.textContainer?.widthTracksTextView = true
        f.string = old?.text ?? st.highlightText
        f.selectAll(nil)
        sv.documentView = f
        let row = IBSwatchRow(frame: NSRect(x: 0, y: 4, width: 240, height: 24))
        row.selected = old?.color ?? st.highlightColor
        box.addSubview(sv)
        box.addSubview(row)
        a.accessoryView = box
        a.addButton(withTitle: "Highlight")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal().rawValue == 1000 else { return }
        let h = IBHighlight(text: f.string.trimmingCharacters(in: .whitespacesAndNewlines), color: row.selected)
        st.highlightText = h.text
        st.highlightColor = h.color
        st.saveSettings()
        change("Highlight") { d in d.state.highlights[path] = h }
    }

    @objc private func menuRemoveHighlight(_ s: Any?) {
        guard let path = menuPicture else { return }
        change("Remove Highlight") { d in d.state.highlights.removeValue(forKey: path) }
    }

    // MARK: Placeholders and Markers (alpha.117)

    @objc fileprivate func markChanged(_ sender: Any?) {
        let st = IBStore.shared
        st.markText = markText.stringValue
        st.markColor = markSwatches.selected
        st.markVertical = markShape.selectedSegment == 1
        st.saveSettings()
        refreshMarkTiles()
    }

    private func refreshMarkTiles() {
        for t in [placeholderTile, markerTile] {
            t.text = markText.stringValue
            t.color = markSwatches.selected
        }
        placeholderTile.vertical = markShape.selectedSegment == 1
    }

    /// What a box dragged from the sidebar carries (read when the drag starts, so the text typed last counts).
    private func newMark(_ kind: String) -> [String: Any]? {
        markChanged(nil)
        let text = markText.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == "marker" { return ["kind": "marker", "text": text, "color": markSwatches.selected] }
        let ph = IBPlaceholder(text: text, color: markSwatches.selected, vertical: markShape.selectedSegment == 1)
        return ["kind": "placeholder", "path": ph.path]
    }

    /// The crop tool for the selected pages (docs/INSTABINDER.md section 10); OK is one Undo step.
    @objc fileprivate func openCrop(_ s: Any?) {
        let sel = selectedPages.filter { !$0.isMarker && !$0.images.allSatisfy { IBPlaceholder.isPlaceholder($0) } }
        if sel.isEmpty { statusLabel.stringValue = "Select the pages to crop first (markers and placeholders have nothing to crop)."; return }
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
        nameField.widthAnchor.constraint(equalToConstant: 230).isActive = true
        nameField.toolTip = "The name of the exported files. Single pages get their shot added (name_DSC1234), the View PDF gets _View. A name already used gets _R, _RA... (nothing is written over)."
        folderLabel.font = NSFont.systemFont(ofSize: 11)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        folderLabel.isSelectable = true
        exportStatus.font = NSFont.systemFont(ofSize: 11)
        exportStatus.textColor = .secondaryLabelColor
        exportStatus.translatesAutoresizingMaskIntoConstraints = false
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
            // alpha.165: a preset from another Mac's binder, not on this one
            p.toolTip = known.contains(want) ? nil
                : "\u{201C}\(want)\u{201D} is not on this Mac (set on another Mac): InDesign can't use it here. Choose one of this Mac's presets."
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
        folderLabel.toolTip = doc.exportFolder.isEmpty ? nil : doc.exportFolder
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

    /// alpha.165 (user): a binder (or InstaBinder preset) set up on another Mac may name a PDF preset this Mac doesn't
    /// have - InDesign then stops with an engine error. Asked first: use this Mac's default, export anyway, or cancel.
    fileprivate func pdfPresetsHere(_ d: IBDoc, _ o: IBOutputs) -> Bool {
        let st = IBStore.shared
        var missing: [(String, String)] = []
        if o.pdf && !st.pdfPresetHere(d.settings.pdfPreset) { missing.append(("PDF", d.settings.pdfPreset)) }
        if o.view && !st.pdfPresetHere(d.settings.viewPreset) { missing.append(("View PDF", d.settings.viewPreset)) }
        if missing.isEmpty { return true }
        let def = IBSettings()
        let a = PluginAlert()
        a.messageText = missing.count == 1 ? "The \(missing[0].0) preset \u{201C}\(missing[0].1)\u{201D} is not on this Mac"
            : "The PDF presets \u{201C}\(missing[0].1)\u{201D} and \u{201C}\(missing[1].1)\u{201D} are not on this Mac"
        a.informativeText = "This binder's export settings were made on another Mac. InDesign can only use the PDF presets installed on the Mac that exports.\n\nUse this Mac's \(def.pdfPreset) / \(def.viewPreset), or choose presets in the Export section. To bring that Mac's presets here: on that Mac, File > Export PhotoLab Data (with \u{201C}PDF presets\u{201D}), then File > Import PhotoLab Data on this one.\n\n(Refresh List from InDesign in the preset menu if you just added one.)"
        a.alertStyle = .warning
        a.addButton(withTitle: "Use This Mac\u{2019}s Defaults")
        a.addButton(withTitle: "Export Anyway")
        a.addButton(withTitle: "Cancel")
        switch a.runModal().rawValue {
        case 1000:
            change("Choose PDF Preset") { d in
                if !st.pdfPresetHere(d.settings.pdfPreset) { d.settings.pdfPreset = def.pdfPreset }
                if !st.pdfPresetHere(d.settings.viewPreset) { d.settings.viewPreset = def.viewPreset }
            }
            fillPresetPopups()
            return true
        case 1001: return true
        default: return false
        }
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
    /// Stop: the export running ends after the document InDesign is making; the waiting ones are dropped.
    @objc fileprivate func stopExport(_ sender: Any?) {
        for j in exportJobs where j.state == .waiting { j.state = .stopped }
        if let w = exportJobs.first(where: { $0.state == .working }) { w.stop.value = 1; w.detail = "stopping after the document InDesign is making" }
        refreshQueue()
    }

    /// alpha.117 (user): before an export: unhandled highlights, placeholders, typos and missing links. Captions
    /// the spelling checker has passed since their last change are not checked again: their flagged words are
    /// listed as ignored. Missing pictures are looked for off the main thread (they may be on a share).
    fileprivate func preflight(_ pages: [IBPage], _ d: IBDoc, then: @escaping (Bool) -> Void) {
        let images = Array(Set(pages.flatMap { $0.images })).filter { !IBPlaceholder.isPlaceholder($0) }
        exportStatus.stringValue = "Preflight\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let missing = images.filter { !FileManager.default.fileExists(atPath: $0) }.count
            DispatchQueue.main.async {
                guard let me = self else { return }
                me.exportStatus.stringValue = ""
                guard me.docs.contains(where: { $0 === d }), d === me.doc else { return }    // another binder now: not this export
                var f = IBPreflight.basics(pages, highlights: d.state.highlights)
                f.missing = missing
                let real = pages.filter { !$0.isMarker }
                if real.contains(where: { !$0.overrideGlobal }) {
                    f.addWords(IBSpellWindow.misspelled(d.settings.globalCaption), clean: d.state.globalSpellChecked == d.settings.globalCaption)
                }
                for p in real { f.addWords(IBSpellWindow.misspelled(p.spellText), clean: p.spellClean) }
                let t = f.text
                let a = PluginAlert()
                a.messageText = t.title
                a.informativeText = t.lines.joined(separator: "\n")
                    + (f.typos.isEmpty ? "" : "\n\nCheck Spelling\u{2026} (Captions tools) goes through them.")
                a.alertStyle = f.problems ? .warning : .informational
                a.addButton(withTitle: f.problems ? "Export Anyway" : "Export")
                a.addButton(withTitle: "Cancel")
                then(a.runModal().rawValue == 1000)
            }
        }
    }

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

    fileprivate func startExport(_ kind: ExportKind, preflighted: Bool = false) {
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
        if !pages.contains(where: { !$0.isMarker }) { exportStatus.stringValue = "Markers are not exported. Select pages of the binder."; return }
        if kind == .selectedIndividual { pages = pages.filter { !$0.isMarker } }
        let outputs = IBOutputs(d.settings)
        if !outputs.any { exportStatus.stringValue = "Tick at least one of Indd, IDML, PDF, View PDF."; return }
        guard needInDesign() else { return }
        guard pdfPresetsHere(d, outputs) else { return }
        if !preflighted {
            // alpha.117 (user): the preflight first - highlights, placeholders, typos, missing links
            preflight(pages, d) { [weak self] go in if go { self?.startExport(kind, preflighted: true) } }
            return
        }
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
        // alpha.115 (user): selected pages combined carry their page numbers in the name (name_p1-p8)
        let range = IBExport.pageRangeName(pages.map { d.state.pageNumber($0.id) })
        let sets: [IBExportSet]
        switch kind {
        case .selectedIndividual: sets = pages.map { IBExportSet(base: name + "_" + IBExport.shotsName($0), pages: [$0]) }
        case .selectedCombined: sets = [IBExportSet(base: range.isEmpty ? name : name + "_" + range, pages: pages)]
        case .full: sets = [IBExportSet(base: name, pages: pages)]
        }
        let total = d.state.pageCount
        let title: String
        switch kind {
        case .full: title = "Full binder, \(total) page\(total == 1 ? "" : "s")"
        case .selectedCombined: title = "Pages \(range) combined"
        case .selectedIndividual: title = "\(pages.count) page\(pages.count == 1 ? "" : "s") one by one"
        }
        enqueueExport(d, pages: pages, sets: sets, folder: folder, name: name, outputs: outputs, title: title + " \u{2192} " + name)
    }

    /// The export of `sets` (pages of `d`) put in the queue: captions with every variable, the pictures' shapes, then
    /// InDesign, one document after another. alpha.133: also Live Binder's PDFs (`live`, `onDone` with the report).
    @discardableResult
    fileprivate func enqueueExport(_ d: IBDoc, pages: [IBPage], sets: [IBExportSet], folder: String, name: String, outputs: IBOutputs,
                                   title: String, live: Bool = false, onDone: ((IBExportReport) -> Void)? = nil) -> IBExportJob {
        // Captions with InstaBinder's own variables now; PhotoLab's below (off the main thread).
        let total = d.state.pageCount
        var captions: [String: (global: String, custom: String)] = [:]
        var numberedCaps: [String: [String]] = [:]
        var shotCaps: [String: [String]] = [:]
        var numbers: [String: Int] = [:]
        var globalSteps: [String: [IBCaptionStep]] = [:]          // alpha.165: the caption preset's steps per page
        for p in pages where !p.isMarker {
            let n = d.state.pageNumber(p.id)
            numbers[p.id] = n
            let gs = IBCaptions.steps(p, d.settings, number: n, total: total)
            if !gs.isEmpty { globalSteps[p.id] = gs }
            captions[p.id] = (IBCaptions.own(IBCaptions.globalTemplate(p, d.settings), page: p, number: n, total: total),
                              IBCaptions.own(p.custom, page: p, number: n, total: total))
            if !p.customs.isEmpty { numberedCaps[p.id] = p.customs.map { IBCaptions.own($0.text, page: p, number: n, total: total) } }
            if p.hasShotCaptions {
                // each photo's own variables ({filename} is that photo's)
                shotCaps[p.id] = p.images.map { img in
                    var one = p
                    one.images = [img]
                    return IBCaptions.own(p.shots[img] ?? "", page: one, number: n, total: total)
                }
            }
        }
        let highlightsNow = d.state.highlights
        var aspects: [String: CGFloat] = [:]
        for p in pages { for img in p.images { if let a = IBPictures.shared.aspect(img) { aspects[img] = a } } }
        var exportSettings = d.settings
        let template = templatePath, env = engine(), turnsNow = d.state.turns
        if live {
            // alpha.165: Live Binder asks nothing - a PDF preset this Mac doesn't have (set on another Mac) gives way
            // to this Mac's default instead of an InDesign engine error
            let def = IBSettings()
            if !IBStore.shared.pdfPresetHere(exportSettings.pdfPreset) { exportSettings.pdfPreset = def.pdfPreset }
            if !IBStore.shared.pdfPresetHere(exportSettings.viewPreset) { exportSettings.viewPreset = def.viewPreset }
        }
        let settings = exportSettings
        let exportName = d.exportName, exportFolder = d.exportFolder, binderName = d.name.isEmpty ? name : d.name
        let job = IBExportJob(title: title)
        job.live = live
        job.docPages = sets.map { $0.pages.filter { !$0.isMarker }.count }
        let stop = job.stop
        job.work = { [weak self] job in
            DispatchQueue.main.async { job.detail = "checking the pictures"; self?.refreshQueue() }
            let images = Array(Set(pages.flatMap { $0.images })).filter { !IBPlaceholder.isPlaceholder($0) }.sorted()
            // the preflight let the user go on with missing pictures: their frames are left empty
            let missing = Set(images.filter { !FileManager.default.fileExists(atPath: $0) })
            var asp = aspects
            for img in images where asp[img] == nil && !missing.contains(img) {
                if let i = PluginKit.shared.picture(img, maxPixels: 256), let r = i.representations.first, r.pixelsWide > 0, r.pixelsHigh > 0 {
                    asp[img] = CGFloat(r.pixelsWide) / CGFloat(r.pixelsHigh)
                }
            }
            var caps = captions
            var nums = numberedCaps
            var shotTexts = shotCaps
            var items: [[String: Any]] = []
            var keys: [(String, Int)] = []          // -1 global, -2 custom, k a numbered custom caption, 1000 + k photo k's
            for p in pages {
                guard let c = caps[p.id], let first = p.images.first(where: { !IBPlaceholder.isPlaceholder($0) && !missing.contains($0) }) else { continue }
                let seq = numbers[p.id] ?? 1
                if let gs = globalSteps[p.id] {
                    items.append(["path": first, "text": c.global, "seq": seq, "steps": IBCaptionStep.encode(gs)]); keys.append((p.id, -1))
                } else if IBCaptions.hasToken(c.global) { items.append(["path": first, "text": c.global, "seq": seq]); keys.append((p.id, -1)) }
                if IBCaptions.hasToken(c.custom) { items.append(["path": first, "text": c.custom, "seq": seq]); keys.append((p.id, -2)) }
                for (k, t) in (nums[p.id] ?? []).enumerated() where IBCaptions.hasToken(t) { items.append(["path": first, "text": t, "seq": seq]); keys.append((p.id, k)) }
                for (k, t) in (shotTexts[p.id] ?? []).enumerated() where IBCaptions.hasToken(t) && k < p.images.count
                    && !IBPlaceholder.isPlaceholder(p.images[k]) && !missing.contains(p.images[k]) {
                    items.append(["path": p.images[k], "text": t, "seq": seq]); keys.append((p.id, 1000 + k))
                }
            }
            if !items.isEmpty, let texts = PluginKit.shared.callAndWait("host.template.render", ["items": items], timeout: 300).result?["texts"] as? [String],
                texts.count == keys.count {
                for (i, k) in keys.enumerated() {
                    if k.1 >= 1000 {
                        if var a = shotTexts[k.0], k.1 - 1000 < a.count { a[k.1 - 1000] = texts[i]; shotTexts[k.0] = a }
                    } else if k.1 >= 0 {
                        if var a = nums[k.0], k.1 < a.count { a[k.1] = texts[i]; nums[k.0] = a }
                    } else if var c = caps[k.0] {
                        if k.1 == -1 { c.global = texts[i] } else { c.custom = texts[i] }
                        caps[k.0] = c
                    }
                }
            }
            let exporter = IBExporter(env: env)
            let report = exporter.run(sets, folder: folder, outputs: outputs, settings: settings, template: template, captions: caps,
                                      aspect: { asp[$0] }, turns: turnsNow, numbered: nums, highlights: highlightsNow, missing: missing,
                                      shots: shotTexts,
                                      binderLabel: { one in
                var f = IBBinderFile()
                f.name = binderName
                f.settings = settings
                f.state.pages = one.pages
                for p in one.pages { for img in p.images { if let t = turnsNow[img] { f.state.turns[img] = t } } }
                for p in one.pages { for img in p.images { if let h = highlightsNow[img] { f.state.highlights[img] = h } } }
                f.exportName = exportName
                f.exportFolder = exportFolder
                for p in one.pages { for img in p.images { if let a = asp[img] { f.aspects[img] = a } } }
                return f.data().flatMap { String(data: $0, encoding: .utf8) } ?? ""
            }, stop: { stop.value != 0 }, progress: { k, n in
                DispatchQueue.main.async {
                    // alpha.133: the pace of this Mac learned from each document made (the progress bar's estimate)
                    let now = Date()
                    if k > job.docIndex, job.docIndex < job.docPages.count {
                        IBStore.shared.learnPace(now.timeIntervalSince(job.docStarted), pages: job.docPages[job.docIndex])
                    }
                    job.docIndex = k
                    job.docStarted = now
                    job.detail = n == 1 ? "InDesign is making it" : "InDesign is making \(min(k + 1, n)) of \(n)"
                    self?.refreshQueue()
                }
            })
            let learned = asp
            DispatchQueue.main.async {
                IBPictures.shared.learn(learned)
                self?.finishExport(report, folder: folder, missing: [], job: job)
                onDone?(report)
            }
        }
        exportJobs.append(job)
        exportStatus.stringValue = exportJobs.contains { $0.state == .working } ? "Added to the queue." : ""
        refreshQueue()
        runNextJob()
        return job
    }

    // MARK: The export queue (alpha.115, user): exports wait their turn instead of blocking

    fileprivate func runNextJob() {
        if exportJobs.contains(where: { $0.state == .working }) { return }
        // alpha.166 (user): a Live Binder's page exports go first - nothing else makes them wait
        guard let next = exportJobs.first(where: { $0.state == .waiting && $0.live }) ?? exportJobs.first(where: { $0.state == .waiting }) else {
            refreshQueue(); return
        }
        next.state = .working
        next.docIndex = 0
        next.docStarted = Date()
        refreshQueue()
        DispatchQueue.global(qos: .userInitiated).async { next.work?(next) }
    }

    fileprivate func refreshQueue() {
        for v in queueStack.arrangedSubviews { queueStack.removeArrangedSubview(v); v.removeFromSuperview() }
        let shown = exportJobs.suffix(12)
        if shown.isEmpty {
            let l = label("No exports yet.")
            queueStack.addArrangedSubview(l)
        }
        for j in shown {
            let l = NSTextField(labelWithString: "")
            l.font = NSFont.systemFont(ofSize: 11)
            l.lineBreakMode = .byTruncatingMiddle
            l.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
            let mark: String
            switch j.state {
            case .waiting: mark = "\u{23F3} waiting"; l.textColor = .secondaryLabelColor
            case .working: mark = "\u{25B6} " + (j.detail.isEmpty ? "working" : j.detail); l.textColor = .labelColor
            case .done: mark = "\u{2713} " + j.detail; l.textColor = NSColor.systemGreen
            case .failed: mark = "\u{2717} " + j.detail; l.textColor = NSColor.systemRed
            case .stopped: mark = "\u{25A0} stopped"; l.textColor = .secondaryLabelColor
            }
            l.stringValue = j.title + " \u{2014} " + mark
            l.toolTip = l.stringValue
            queueStack.addArrangedSubview(l)
        }
        stopButton.isEnabled = exportJobs.contains { $0.state == .working || $0.state == .waiting }
        refreshProgress()
    }

    @objc fileprivate func clearFinishedJobs(_ sender: Any?) {
        exportJobs.removeAll { $0.state == .done || $0.state == .failed || $0.state == .stopped }
        refreshQueue()
    }

    fileprivate func finishExport(_ report: IBExportReport?, folder: String, missing: [String], job: IBExportJob) {
        defer {
            lastFinished = ((job.state == .done ? "Exported 100 % \u{2014} " : job.state == .stopped ? "Stopped \u{2014} " : "Not all exported \u{2014} ") + job.title, Date())
            refreshQueue()
            runNextJob()
        }
        if !missing.isEmpty {
            job.state = .failed
            job.detail = "\(missing.count) picture\(missing.count == 1 ? " is" : "s are") missing"
            exportStatus.stringValue = "Not exported: \(missing.count) picture\(missing.count == 1 ? " is" : "s are") missing."
            if job.live { return }          // alpha.142: Live Binder's exports never stop the work with a dialog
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
        job.state = r.stopped ? .stopped : (r.failed.isEmpty ? .done : .failed)
        job.detail = "\(r.made.count) file\(r.made.count == 1 ? "" : "s")" + (r.failed.isEmpty ? "" : ", \(r.failed.count) failed")
        if job.live {
            // alpha.142: Live Binder's exports (pages, combined files) run unattended: their notes go into the status
            // line and the queue, never a dialog that would hold up the next one
            if let first = r.failed.first.map({ "\($0.name): \($0.why)" }) ?? r.notes.first { exportStatus.stringValue = t + " \u{2014} " + first }
            return
        }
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

// MARK: - Search, Stay on top, Spelling (alpha.115)

extension IBWindowController {
    private func jumpSearch(forward: Bool, fresh: Bool) {
        let q = search.stringValue
        let ps = doc.state.pages
        if q.trimmingCharacters(in: .whitespaces).isEmpty { searchCount.stringValue = ""; return }
        let cur = fresh ? -1 : (mainGrid.selectedIDsInOrder.first.flatMap { id in ps.firstIndex { $0.id == id } } ?? -1)
        let hits = ps.indices.filter { IBSearch.matches(ps[$0], q) }
        guard let i = IBSearch.next(ps, q, from: cur, forward: forward) else {
            searchCount.stringValue = "No page matches"
            searchCount.textColor = .systemOrange
            return
        }
        activeGrid = mainGrid
        mainGrid.select([ps[i].id], scrollTo: ps[i].id)
        searchCount.textColor = .secondaryLabelColor
        searchCount.stringValue = "Page \(i + 1): match \((hits.firstIndex(of: i) ?? 0) + 1) of \(hits.count)"
    }

    /// Typing goes to the first matching page; Return (the same text again) and the arrows to the next / previous.
    @objc fileprivate func searchChanged(_ sender: NSSearchField) {
        let q = sender.stringValue
        let again = q == lastSearch
        lastSearch = q
        jumpSearch(forward: true, fresh: !again)
    }

    @objc fileprivate func searchNext(_ sender: Any?) { lastSearch = search.stringValue; jumpSearch(forward: true, fresh: false) }
    @objc fileprivate func searchPrev(_ sender: Any?) { lastSearch = search.stringValue; jumpSearch(forward: false, fresh: false) }

    @objc fileprivate func stayOnTopChanged(_ sender: NSButton) {
        IBStore.shared.stayOnTop = sender.state == .on
        IBStore.shared.saveSettings()
        PluginKit.applyLevels()
    }

    @objc fileprivate func openSpelling(_ sender: Any?) {
        window.makeFirstResponder(nil)
        IBSpellWindow.shared.open(self)
    }

    // What the spelling checker checks: the global caption, then each page's own global caption and custom caption.
    func spellFields() -> [IBSpellField] {
        let d = doc
        var out = [IBSpellField(page: nil, kind: .global, text: d.settings.globalCaption, place: "Global caption")]
        for p in d.state.pages where !p.isMarker {
            let i = d.state.pageNumber(p.id)
            if p.overrideGlobal && !p.global.isEmpty { out.append(IBSpellField(page: p.id, kind: .override, text: p.global, place: "Page \(i): its own global caption")) }
            if !p.custom.isEmpty { out.append(IBSpellField(page: p.id, kind: .custom, text: p.custom, place: "Page \(i): custom caption")) }
            for (k, c) in p.customs.enumerated() where !c.text.isEmpty {
                out.append(IBSpellField(page: p.id, kind: .numbered, text: c.text, place: "Page \(i): custom caption \(k + 1)", index: k))
            }
            if p.hasShotCaptions {
                for (k, img) in p.images.enumerated() {
                    guard let t = p.shots[img], !t.isEmpty else { continue }
                    out.append(IBSpellField(page: p.id, kind: .shot, text: t, place: "Page \(i): caption of photo \(k + 1)", key: img))
                }
            }
        }
        return out
    }

    /// alpha.117: the spelling checker went past `fields[..<upTo]`: pages whose captions were all among them are
    /// clean (the preflight trusts them until their text changes). Not an Undo step.
    func spellPassed(_ fields: [IBSpellField], upTo n: Int) {
        if docs.isEmpty { return }
        let d = doc
        var passed: [String: Bool] = [:]
        for (i, f) in fields.enumerated() { let key = f.page ?? ""; passed[key] = (passed[key] ?? true) && i < n }
        var any = false
        for (id, ok) in passed where ok {
            if id.isEmpty {
                if d.state.globalSpellChecked != d.settings.globalCaption { d.state.globalSpellChecked = d.settings.globalCaption; any = true }
            } else if let p = d.state.page(id), !p.spellClean {
                d.state.update(id) { $0.spellChecked = $0.spellText }
                any = true
            }
        }
        if any { changed(d, tools: false) }
    }

    /// A correction from the spelling checker (one Undo step each).
    func spellReplace(_ f: IBSpellField, range: NSRange, with word: String) -> String? {
        var result: String? = nil
        change("Spelling") { d in
            func fix(_ t: String) -> String {
                let ns = t as NSString
                guard range.location + range.length <= ns.length else { return t }
                return ns.replacingCharacters(in: range, with: word)
            }
            switch f.kind {
            case .global: d.settings.globalCaption = fix(d.settings.globalCaption); result = d.settings.globalCaption
            case .override: if let id = f.page { d.state.update(id) { $0.global = fix($0.global); result = $0.global } }
            case .custom: if let id = f.page { d.state.update(id) { $0.custom = fix($0.custom); result = $0.custom } }
            case .numbered:
                if let id = f.page { d.state.update(id) { p in
                    if f.index < p.customs.count { p.customs[f.index].text = fix(p.customs[f.index].text); result = p.customs[f.index].text }
                } }
            case .shot:
                if let id = f.page { d.state.update(id) { p in
                    if let t = p.shots[f.key] { p.shots[f.key] = fix(t); result = p.shots[f.key] ?? "" }
                } }
            }
        }
        return result
    }

    func spellReveal(_ f: IBSpellField) {
        guard let id = f.page else { return }
        activeGrid = mainGrid
        mainGrid.select([id], scrollTo: id)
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

// MARK: - Shared binders (alpha.120, IBShare.swift; docs/INSTABINDER.md 21)

/// What an Undo step goes back from (a running text edit updates it as it goes).
final class IBUndoBox {
    var state: IBState
    var settings: IBSettings
    init(_ state: IBState, _ settings: IBSettings) { self.state = state; self.settings = settings }
}

/// Paths are turned into how other Macs find them on one queue each way (each keeps its own memory).
enum IBShareQ {
    static let out = DispatchQueue(label: "instabinder.share.out", qos: .userInitiated)
    static let inbox = DispatchQueue(label: "instabinder.share.in", qos: .userInitiated)
    static var toLab: [String: String] = [:]          // out only
    static var fromLab: [String: String] = [:]        // inbox only

    /// content -> the same with "lab:" names for pictures on shares (out queue).
    static func labify(_ c: [String: Any]) -> [String: Any] {
        guard var f = IBBinderFile(json: c) else { return c }
        let unknown = f.paths.filter { toLab[$0] == nil && !$0.hasPrefix("lab:") }.sorted()
        if !unknown.isEmpty, let items = PluginKit.shared.callAndWait("host.paths.lab", ["paths": unknown], timeout: 20).result?["items"] as? [Any],
            items.count == unknown.count {
            for (i, p) in unknown.enumerated() { toLab[p] = (items[i] as? [String: Any]).flatMap(IBShare.token) ?? p }
        }
        var map: [String: String] = [:]
        for p in f.paths { if let t = toLab[p], t != p { map[p] = t } }
        f.mapPaths(map)
        return IBMerge.normalize(f.content) as? [String: Any] ?? c
    }

    /// "lab:" names -> this Mac's paths (inbox queue); a picture on a share this Mac doesn't have keeps its name.
    static func localize(_ c: [String: Any]) -> [String: Any] {
        guard var f = IBBinderFile(json: c) else { return c }
        let unknown = f.paths.filter { $0.hasPrefix("lab:") && fromLab[$0] == nil }.sorted()
        if !unknown.isEmpty {
            let items = unknown.map { IBShare.shareDict($0) ?? [:] }
            if let ps = PluginKit.shared.callAndWait("host.paths.local", ["items": items], timeout: 20).result?["paths"] as? [String], ps.count == unknown.count {
                for (i, t) in unknown.enumerated() where !ps[i].isEmpty { fromLab[t] = ps[i] }
            }
        }
        var map: [String: String] = [:]
        for p in f.paths { if let l = fromLab[p] { map[p] = l } }
        f.mapPaths(map)
        return IBMerge.normalize(f.content) as? [String: Any] ?? c
    }
}

extension IBWindowController {
    /// The binder as it is shared and merged (this Mac's paths).
    func shareContent(_ d: IBDoc, state: IBState? = nil, settings: IBSettings? = nil) -> [String: Any] {
        var f = IBBinderFile()
        f.name = d.name
        f.settings = settings ?? d.settings
        f.state = state ?? d.state
        f.exportName = d.exportName
        f.exportFolder = d.exportFolder
        return IBMerge.normalize(f.content) as? [String: Any] ?? [:]
    }

    private func shareDoc(_ file: String) -> IBDoc? { return docs.first { $0.share?.file == file } }

    /// Opened or first saved: does any other Mac have it open? (PhotoLab asks the lab network.)
    func startShare(_ d: IBDoc) {
        guard d.share == nil, let path = d.savePath else { return }
        let sh = IBShare(file: path)
        d.share = sh
        IBShareQ.out.async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.room.join", ["file": path], timeout: 25)
            DispatchQueue.main.async { self?.joined(d, r) }
        }
    }

    private func joined(_ d: IBDoc, _ r: PluginReply) {
        guard let sh = d.share, docs.contains(where: { $0 === d }) else { return }
        if let me = r.result?["me"] as? [String: Any] {
            sh.me = IBShare.Member(id: me["id"] as? String ?? "", name: me["name"] as? String ?? "", since: (me["since"] as? NSNumber)?.doubleValue ?? 0)
        }
        guard r.result?["ok"] as? Bool == true else {
            switch r.result?["reason"] as? String {
            case "local"?:
                // alpha.121: on this Mac's own disk, in a folder it doesn't share (as far as PhotoLab knows)
                d.labNote = "Not shared: this folder isn't shared from this Mac (if it is: PhotoLab > Window > Lab Network > Add Shared Folder)."
            case "off"?: d.labNote = "Lab Network is off: nobody else can work on this binder with you (PhotoLab: Window > Lab Network)."
            default: d.labNote = "Shared work is not available: did you enable your Lab Network? (PhotoLab: Window > Lab Network)"
            }
            let myID = sh.me.id
            d.share = nil
            refreshStatus()
            checkEditing(d, reachable: [], me: myID)
            return
        }
        sh.members = (r.result?["members"] as? [[String: Any]] ?? []).map {
            IBShare.Member(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", since: ($0["since"] as? NSNumber)?.doubleValue ?? 0)
        }
        sh.joined = true
        PluginKit.shared.log("IB-SHARE-1 InstaBinder: binder opened with \(sh.others.count) other Mac(s)")
        if sh.isWriter {
            sh.rev = 0
            sh.remember(history: shareContent(d), at: 0)
            checkEditing(d, reachable: sh.members.map { $0.id }, me: sh.me.id)
            if d.readOnly == nil, d.share != nil { d.dirty = true; scheduleSave(d) }        // the "editing" stamp
        } else {
            beginJoining(d)
        }
        refreshStatus()
        refreshTabs()
    }

    /// A follower waits for the writer's binder (read only meanwhile).
    private func beginJoining(_ d: IBDoc) {
        guard let sh = d.share, let w = sh.writer else { return }
        sh.waitingForWriter = true
        d.readOnly = "Joining " + w.name + "\u{2026}"
        d.frozen = (d.state, d.settings)
        sendShare(d, to: w.id, ["t": "hello"])
    }

    /// The file says another Mac is writing it, and that Mac is not in the room (lab network off there or
    /// here, or it stopped without saying so): read only, or edit anyway.
    private func checkEditing(_ d: IBDoc, reachable: [String], me: String) {
        guard let e = d.editingOnDisk, let id = e["id"] as? String, !id.isEmpty, id != me,
            !reachable.contains(id), let name = e["name"] as? String else { return }
        d.editingOnDisk = nil
        var when = ""
        if let at = (e["at"] as? NSNumber)?.doubleValue {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = Calendar.current.isDateInToday(Date(timeIntervalSince1970: at)) ? "HH:mm" : "yyyy-MM-dd HH:mm"
            when = " (last saved there " + f.string(from: Date(timeIntervalSince1970: at)) + ")"
        }
        let a = PluginAlert()
        a.messageText = "\u{201C}\(d.title)\u{201D} is open on \(name)"
        a.informativeText = "\(name) has this binder open\(when), but this Mac can't reach \(name) on the lab network, so your changes and theirs would overwrite each other.\n\nDid you enable your Lab Network? It has to be on on both Macs (PhotoLab: Window > Lab Network).\n\nIf \(name) closed InstaBinder without saying so (it crashed or went to sleep), you can edit it anyway."
        a.alertStyle = .warning
        a.addButton(withTitle: "Open Read Only")
        a.addButton(withTitle: "Edit Anyway")
        if a.runModal().rawValue == 1000 {
            d.readOnly = "Read only: open on " + name
            d.frozen = (d.state, d.settings)
            d.dirty = false
            if let sh = d.share {             // not a member of the room: nobody waits for this Mac
                let f = sh.file
                d.share = nil
                IBShareQ.out.async { _ = PluginKit.shared.callAndWait("host.room.leave", ["file": f], timeout: 5) }
            }
        }
        refreshStatus()
    }

    /// Another Mac saved the file and this Mac never heard of it: two writers that can't see each other.
    fileprivate func savedElsewhere(_ d: IBDoc, by name0: String?) {
        let name = name0 ?? "another Mac"
        d.readOnly = "Read only: saved on " + name + " meanwhile"
        d.frozen = (d.state, d.settings)
        refreshStatus()
        PluginKit.shared.log("W-IB-3 InstaBinder: the working file was saved by a Mac this one can't reach; not overwritten", warn: true)
        let a = PluginAlert()
        a.messageText = "\u{201C}\(d.title)\u{201D} was saved on \(name)"
        a.informativeText = "While you worked, \(name) saved this binder, and this Mac can't reach it on the lab network. Your version was not saved over theirs.\n\nDid you enable your Lab Network? (PhotoLab: Window > Lab Network, on both Macs.)\n\nSave a Copy keeps your version as a binder of its own, next to theirs; open the binder again to see theirs."
        a.alertStyle = .warning
        a.addButton(withTitle: "Save a Copy")
        a.addButton(withTitle: "Not Now")
        if a.runModal().rawValue == 1000 { saveCopy(d) }
    }

    /// This Mac's version as a new working file next to the old one; the binder goes on as that file.
    private func saveCopy(_ d: IBDoc) {
        guard let old = d.savePath else { return }
        var file = IBBinderFile()
        let me = d.share?.me.name ?? ""
        file.name = d.name + (me.isEmpty ? " copy" : " (" + me + ")")
        file.settings = d.settings
        file.state = d.state
        file.exportName = d.exportName
        file.exportFolder = d.exportFolder
        file.saveID = ibNewID()
        guard let data = file.data() else { return }
        let params: [String: Any] = ["data": data.base64EncodedString(), "folder": IBNames.folder(old), "name": IBNames.safeFileName(file.name) + ".instabinder"]
        let sid = file.saveID
        saveQueue.async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.files.writeState", params, timeout: 60)
            DispatchQueue.main.async {
                guard let s = self else { return }
                guard let path = r.result?["path"] as? String else {
                    d.lastError = "The copy could not be saved: " + (r.message ?? "no answer") + ". Nothing was lost; this window still has your version."
                    s.refreshStatus()
                    return
                }
                if let sh = d.share { let f = sh.file; IBShareQ.out.async { _ = PluginKit.shared.callAndWait("host.room.leave", ["file": f], timeout: 5) } }
                d.share = nil
                d.savePath = path
                d.name = file.name
                d.knownSaves = [sid]
                d.lastSaveID = sid
                d.readOnly = nil
                d.dirty = false
                s.startShare(d)
                s.refreshStatus()
                s.refreshTabs()
            }
        }
    }

    /// Closing the binder: the writer saves (clearing its "editing" stamp) and tells the others first.
    func stopShare(_ d: IBDoc) {
        guard let sh = d.share else { if d.dirty { save(d) }; return }
        if sh.joined && sh.isWriter && d.writable {
            d.dirty = true
            save(d, wait: true, closing: true)
        }
        d.share = nil
        d.shareTimer?.invalidate()
        let f = sh.file
        IBShareQ.out.async { _ = PluginKit.shared.callAndWait("host.room.leave", ["file": f], timeout: 5) }
    }

    // MARK: Sending

    /// A message to one Mac of the room (`to` = its id) or all (""); `content` goes with "lab:" picture names.
    private func sendShare(_ d: IBDoc, to: String, _ msg: [String: Any], content: [String: Any]? = nil) {
        guard let sh = d.share, sh.joined else { return }
        let file = sh.file
        IBShareQ.out.async {
            var m = msg
            if let c = content { m["file"] = IBShareQ.labify(c) }
            _ = PluginKit.shared.callAndWait("host.room.send", ["file": file, "to": to, "msg": m], timeout: 30)
        }
    }

    /// A change made here: the writer sends everyone the new binder; another Mac sends its binder to the writer.
    func shareLocalChange(_ d: IBDoc) {
        guard let sh = d.share, sh.joined else { return }
        d.shareTimer?.invalidate()
        d.shareTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self, weak d] _ in
            guard let s = self, let dd = d else { return }
            s.sharePush(dd)
        }
    }

    private func sharePush(_ d: IBDoc) {
        guard let sh = d.share, sh.joined, d.readOnly == nil else { return }
        let now = shareContent(d)
        if sh.isWriter {
            if recordOwnChanges(d, now) { publish(d, now) }
        } else if let w = sh.writer {
            sh.seq += 1
            sendShare(d, to: w.id, ["t": "edit", "seq": sh.seq, "base": sh.rev], content: now)
        }
    }

    /// The writer: the places it changed itself since its last revision are its own (for "X changed...").
    @discardableResult
    private func recordOwnChanges(_ d: IBDoc, _ now: [String: Any]) -> Bool {
        guard let sh = d.share else { return false }
        let prev = sh.history[sh.rev] ?? [:]
        if IBMerge.same(prev, now) { return false }
        var ch: [[String]] = []
        IBMerge.changedPaths(prev, now, into: &ch)
        for p in ch { sh.authors[p.joined(separator: "/")] = sh.me.name }
        return true
    }

    /// The writer: a new revision, to everyone.
    private func publish(_ d: IBDoc, _ now: [String: Any]) {
        guard let sh = d.share else { return }
        sh.rev += 1
        sh.remember(history: now, at: sh.rev)
        if sh.isShared { sendSnapshot(d, to: "") }
    }

    private func sendSnapshot(_ d: IBDoc, to: String) {
        guard let sh = d.share else { return }
        let c = sh.history[sh.rev] ?? shareContent(d)
        let ctl: Any = sh.control.map { ["id": $0.id, "name": $0.name] as [String: Any] } ?? NSNull()
        sendShare(d, to: to, ["t": "snap", "rev": sh.rev, "acked": sh.ackedBy, "saved": d.lastSaveID, "control": ctl], content: c)
    }

    /// Which pages this Mac has selected, for the others' "who is where" (after a short pause).
    func sendPresence(_ d: IBDoc) {
        guard let sh = d.share, sh.isShared else { return }
        d.hereTimer?.invalidate()
        d.hereTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self, weak d] _ in
            guard let s = self, let dd = d, dd.share != nil else { return }
            let ids = dd === s.doc ? (s.mainGrid.selectedIDsInOrder + s.outsGrid.selectedIDsInOrder) : []
            s.sendShare(dd, to: "", ["t": "here", "pages": Array(ids.prefix(200))])
        }
    }

    /// Names of the other Macs that have this page selected.
    func presence(_ pageID: String) -> [String] {
        guard !docs.isEmpty, let sh = doc.share, sh.isShared else { return [] }
        return sh.presence.values.filter { $0.pages.contains(pageID) }.map { $0.name }.sorted()
    }

    // MARK: Receiving

    fileprivate func shareNotice(_ method: String, _ params: [String: Any]) {
        guard let file = params["file"] as? String else { return }
        if method == "room.members" {
            roomMembers(file, params["members"] as? [[String: Any]] ?? [])
            return
        }
        guard var msg = params["msg"] as? [String: Any], let from = params["from"] as? [String: Any],
            let fromID = from["id"] as? String else { return }
        let fromName = from["name"] as? String ?? "Another Mac"
        IBShareQ.inbox.async { [weak self] in
            if let c = msg["file"] as? [String: Any] { msg["file"] = IBShareQ.localize(c) }
            DispatchQueue.main.async { self?.roomMessage(file, fromID, fromName, msg) }
        }
    }

    private func roomMembers(_ file: String, _ list: [[String: Any]]) {
        guard let d = shareDoc(file), let sh = d.share, sh.joined else { return }
        let wasWriter = sh.isWriter, oldWriter = sh.writer?.id
        sh.members = list.map {
            IBShare.Member(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", since: ($0["since"] as? NSNumber)?.doubleValue ?? 0)
        }
        let ids = Set(sh.members.map { $0.id })
        for k in sh.presence.keys where !ids.contains(k) { sh.presence.removeValue(forKey: k) }
        if sh.isWriter && !wasWriter {
            // the writer left: this Mac takes over (it holds the whole binder)
            PluginKit.shared.log("IB-SHARE-2 InstaBinder: this Mac now saves a shared binder")
            if sh.waitingForWriter { sh.waitingForWriter = false; d.readOnly = nil }
            sh.ackedBy = [:]
            sh.rev += 1
            sh.remember(history: shareContent(d), at: sh.rev)
            sendSnapshot(d, to: "")
            d.dirty = true
            scheduleSave(d)
        } else if !sh.isWriter, let w = sh.writer, w.id != oldWriter {
            // Review #27 (alpha.125): the new writer counts its versions from where IT was, which may be
            // behind this Mac: its next version is taken whatever its number, and it is asked for one now.
            sh.rev = 0
            if d.readOnly == nil || sh.waitingForWriter { beginJoining(d) } else { sendShare(d, to: w.id, ["t": "hello"]) }
        }
        // alpha.128: the Mac that had control left - everyone edits again
        if sh.isWriter, let ctl = sh.control, !ids.contains(ctl.id) { setControl(d, nil) }
        sendPresence(d)
        refreshStatus()
        mainGrid.needsDisplay = true
        outsGrid.needsDisplay = true
    }

    // MARK: Take control (alpha.128)

    @objc fileprivate func takeControlChanged(_ sender: Any?) {
        let d = doc
        guard let sh = d.share, sh.isShared else { takeControl.state = .off; return }
        let on = takeControl.state == .on
        if sh.isWriter { setControl(d, on ? sh.me : nil) }
        else if let w = sh.writer { sendShare(d, to: w.id, ["t": "control", "on": on]) }
        refreshStatus()
    }

    /// The writer: who has control now; everyone hears it with the next version.
    private func setControl(_ d: IBDoc, _ m: IBShare.Member?) {
        guard let sh = d.share, sh.isWriter else { return }
        if sh.control?.id == m?.id { return }
        sh.control = m
        PluginKit.shared.log(m == nil ? "IB-SHARE-3 InstaBinder: control given back" : "IB-SHARE-3 InstaBinder: a Mac took control")
        publish(d, shareContent(d))
        applyControl(d)
    }

    /// Another Mac has control: read only here (the alert says who); it gave it back: editable again.
    private func applyControl(_ d: IBDoc) {
        guard let sh = d.share else { return }
        let other = sh.isShared ? sh.control.flatMap { $0.id == sh.me.id ? nil : $0 } : nil
        if let o = other {
            let why = "Read only: " + o.name + " took control"
            if !d.controlLock {
                d.controlLock = true
                if d.readOnly == nil { d.readOnly = why; d.frozen = (d.state, d.settings) }
                let a = PluginAlert()
                a.messageText = o.name + " took control"
                a.informativeText = "Only " + o.name + " can change this binder until it gives control back. You can still look through it, preview and export."
                DispatchQueue.main.async { _ = a.runModal() }
            }
        } else if d.controlLock {
            d.controlLock = false
            if d.readOnly?.hasPrefix("Read only: ") == true && d.readOnly?.hasSuffix(" took control") == true { d.readOnly = nil }
        }
        refreshStatus()
    }

    private func roomMessage(_ file: String, _ fromID: String, _ fromName: String, _ msg: [String: Any]) {
        guard let d = shareDoc(file), let sh = d.share, sh.joined else { return }
        let t = msg["t"] as? String ?? ""
        let num = { (k: String) -> Int in (msg[k] as? NSNumber)?.intValue ?? 0 }
        switch t {
        case "hello":
            if sh.isWriter { sendSnapshot(d, to: fromID) }
            sendPresence(d)
        case "snap":
            guard !sh.isWriter, let c = msg["file"] as? [String: Any] else { return }
            let r = num("rev")
            if r <= sh.rev && sh.confirmed != nil && !sh.waitingForWriter { return }
            if let a = (msg["acked"] as? [String: Any])?[sh.me.id] as? NSNumber { sh.ackedSeq = max(sh.ackedSeq, a.intValue) }
            if let s = msg["saved"] as? String, !s.isEmpty { d.knownSaves.insert(s) }
            var next = c
            if sh.ackedSeq < sh.seq, let base = sh.confirmed {
                // changes of this Mac the writer has not taken yet stay on top of its binder
                var x: [[String]] = []
                next = IBMerge.merge(base: base, mine: shareContent(d), theirs: c, conflicts: &x) as? [String: Any] ?? c
            }
            let resend = sh.waitingForWriter && sh.ackedSeq < sh.seq
            sh.confirmed = c
            sh.rev = r
            if sh.waitingForWriter { sh.waitingForWriter = false; d.readOnly = nil }
            let cj = msg["control"] as? [String: Any]
            sh.control = cj.flatMap { j in (j["id"] as? String).map { IBShare.Member(id: $0, name: j["name"] as? String ?? "", since: 0) } }
            applyShared(d, next)
            applyControl(d)
            if resend { sharePush(d) }
        case "edit":
            guard sh.isWriter, d.writable, let c = msg["file"] as? [String: Any] else { return }
            if let ctl = sh.control, ctl.id != fromID {
                // alpha.128: another Mac has control - not taken; that Mac gets the binder as it is
                sh.ackedBy[fromID] = max(sh.ackedBy[fromID] ?? 0, num("seq"))
                sendShare(d, to: fromID, ["t": "rejected", "seq": num("seq"), "items": [ctl.name + " has taken control of this binder, so your change was not applied."]])
                sendSnapshot(d, to: fromID)
                return
            }
            let seq = num("seq")
            guard let base = sh.history[num("base")] else {
                // made on a revision too old to merge: that Mac gets the binder again and resends
                sendSnapshot(d, to: fromID)
                sendShare(d, to: fromID, ["t": "resync"])
                return
            }
            let mine = shareContent(d)
            recordOwnChanges(d, mine)
            var conflicts: [[String]] = []
            let merged = IBMerge.merge(base: base, mine: mine, theirs: c, conflicts: &conflicts) as? [String: Any] ?? mine
            var ch: [[String]] = []
            IBMerge.changedPaths(mine, merged, into: &ch)
            if !conflicts.isEmpty {
                var lines: [String] = []
                for p in conflicts {
                    let l = conflictText(p, by: sh.author(of: p) ?? "Another Mac", d)
                    if !lines.contains(l) { lines.append(l) }
                }
                sendShare(d, to: fromID, ["t": "rejected", "seq": seq, "items": lines])
            }
            sh.ackedBy[fromID] = max(sh.ackedBy[fromID] ?? 0, seq)
            // alpha.128: applied whenever the merge changed anything (a new order of pages included)
            if !ch.isEmpty || !IBMerge.same(mine, merged) {
                applyShared(d, merged)
                for p in ch { sh.authors[p.joined(separator: "/")] = fromName }
            }
            publish(d, shareContent(d))
        case "control":
            // alpha.128: a Mac takes control or gives it back (the writer decides; first come, first served)
            guard sh.isWriter else { return }
            let on = (msg["on"] as? NSNumber)?.boolValue ?? false
            if on {
                if let ctl = sh.control, ctl.id != fromID {
                    sendShare(d, to: fromID, ["t": "rejected", "items": [ctl.name + " already has control of this binder."]])
                    sendSnapshot(d, to: fromID)
                } else {
                    setControl(d, IBShare.Member(id: fromID, name: fromName, since: 0))
                }
            } else if sh.control?.id == fromID {
                setControl(d, nil)
            }
        case "resync":
            if !sh.isWriter { sharePush(d) }
        case "rejected":
            let lines = msg["items"] as? [String] ?? []
            if lines.isEmpty { return }
            let a = PluginAlert()
            a.messageText = lines.count == 1 ? "Your change was not applied" : "Some of your changes were not applied"
            a.informativeText = lines.joined(separator: "\n")
            a.alertStyle = .informational
            a.runModal()
        case "saved":
            if let s = msg["id"] as? String, !s.isEmpty { d.knownSaves.insert(s); d.lastSaveID = s }
        case "here":
            sh.presence[fromID] = (fromName, msg["pages"] as? [String] ?? [])
            if d === doc { mainGrid.needsDisplay = true; outsGrid.needsDisplay = true }
        default:
            break
        }
    }

    /// Another Mac's binder (or the merge of it) shown here: not sent back, not an Undo step. The writer saves it.
    private func applyShared(_ d: IBDoc, _ j: [String: Any]) {
        guard let f = IBBinderFile(json: j) else { return }
        d.state = f.state
        d.settings = f.settings
        d.exportName = f.exportName
        d.exportFolder = f.exportFolder
        if !f.name.isEmpty { d.name = f.name }
        d.frozen = (d.state, d.settings)
        applyingRemote = true
        changed(d, tools: true)
        applyingRemote = false
        if d === doc { refreshPageTools() }
    }

    /// "iMac3 changed the same custom caption on page 12 at the same time, so your change was not applied."
    private func conflictText(_ p: [String], by: String, _ d: IBDoc) -> String {
        var what = "thing", place = ""
        if let first = p.first, first == "pages" || first == "outs", p.count >= 2 {
            let n = d.state.pageNumber(p[1])
            place = n > 0 ? " on page \(n)" : (first == "outs" ? " in Outs" : "")
            switch p.count >= 3 ? p[2] : "" {
            case "custom", "customAlign", "customStyle", "customNewLine": what = "custom caption"
            case "global", "override": what = "global caption of that page"
            case "customs": what = "numbered custom caption"
            case "images", "layout", "cslots", "customLayout": what = "pictures"
            case "crops", "fit": what = "crop"
            case "marker": what = "marker"
            default: what = "page"
            }
        } else {
            switch p.first ?? "" {
            case "settings": what = p.count > 1 && p[1] == "globalCaption" ? "global caption" : "binder settings"
            case "highlights": what = "highlight"
            case "turns": what = "rotation of a picture"
            case "exportName": what = "file name"
            case "exportFolder": what = "export location"
            case "name": what = "binder name"
            default: what = "thing"
            }
        }
        return "\(by) changed the same \(what)\(place) at the same time, so your change was not applied."
    }
}

// MARK: - alpha.133 (user): the export progress bar, and Live Binder (BinderDrop's watched folder, in InstaBinder)

extension IBWindowController {
    /// The bar at the bottom left while an export runs: how far it is (estimated within a document from its pages and
    /// this Mac's pace), how many wait, what it is.
    fileprivate func refreshProgress() {
        guard let status = exportProgress.superview else { return }
        let W = status.bounds.width
        let waiting = exportJobs.filter { $0.state == .waiting }.count
        if let j = exportJobs.first(where: { $0.state == .working }) {
            let f = IBProgress.fraction(docPages: j.docPages, index: j.docIndex, elapsed: Date().timeIntervalSince(j.docStarted),
                                        secondsPerPage: IBStore.shared.secondsPerPage)
            let t = IBProgress.text(fraction: f, waiting: waiting, title: j.title)
            for v in [exportProgress, panelProgress] {
                v.isHidden = false
                v.fraction = f
                v.text = t
                v.toolTip = t + (j.detail.isEmpty ? "" : "\n" + j.detail)
            }
            statusLabel.frame = NSRect(x: 404, y: 7, width: max(40, W - 925 - 392), height: 16)
            if progressTimer == nil {
                let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in self?.refreshProgress() }
                RunLoop.main.add(timer, forMode: .common)      // also while a menu or a dialog is open
                progressTimer = timer
            }
        } else if let lf = lastFinished, Date().timeIntervalSince(lf.at) < 4 {
            for v in [exportProgress, panelProgress] {
                v.isHidden = false
                v.fraction = 1
                v.text = lf.text
                v.toolTip = lf.text
            }
            statusLabel.frame = NSRect(x: 404, y: 7, width: max(40, W - 925 - 392), height: 16)
            if progressTimer == nil {
                let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in self?.refreshProgress() }
                RunLoop.main.add(timer, forMode: .common)
                progressTimer = timer
            }
        } else {
            lastFinished = nil
            exportProgress.isHidden = true
            panelProgress.isHidden = true
            statusLabel.frame = NSRect(x: 12, y: 7, width: max(40, W - 925), height: 16)
            progressTimer?.invalidate()
            progressTimer = nil
        }
    }

    /// The top bar's buttons right-aligned in one row, each as wide as its title, 6 points apart: (Apply) New Binder,
    /// Live Binder, Open Binder, Close Binder; the binders' tabs take the room to their left.
    fileprivate func layoutTopBar() {
        guard let top = topBar else { return }
        IBTopBar.layout([applyButton, newButton, liveButton, openButton, closeButton], in: top, tabs: tabs)
        top.needsDisplay = true
    }

    /// The X on a binder's tab (alpha.135, user): close it (saved) or cancel it (its working file into the Trash).
    @objc fileprivate func tabCloseClicked(_ sender: Any?) {
        let i = tabs.closingSegment
        guard i >= 0 && i < docs.count else { return }
        window.makeFirstResponder(nil)
        if i != current { switchTo(i) }
        let d = doc
        let a = PluginAlert()
        a.messageText = "Close \u{201C}\(d.title)\u{201D}?"
        let shared = d.share?.isShared ?? false
        let canTrash = d.savePath != nil && d.writable && !shared
        a.informativeText = "Close Binder: it is saved and can be opened again.\n\nCancel Binder: it is closed without saving"
            + (canTrash ? ", and its working file (.instabinder) goes to the Trash." : shared ? " here (other Macs have it open, so its working file stays)." : ".")
            + " Exported PDFs and the pictures are never touched."
        a.addButton(withTitle: "Close Binder")
        a.addButton(withTitle: "Cancel Binder")
        a.addButton(withTitle: "Keep Open")
        let r = a.runModal().rawValue
        guard docs.contains(where: { $0 === d }) else { return }
        if r == 1000 { closeBinder(nil); return }
        if r != 1001 { return }
        d.liveWatcher?.stop()
        d.liveWatcher = nil
        d.saveTimer?.invalidate()
        d.dirty = false
        if shared { stopShare(d) }          // others have it open: it stays theirs as it is
        else if let sh = d.share {          // leave the room without saving
            d.share = nil
            d.shareTimer?.invalidate()
            let f = sh.file
            IBShareQ.out.async { _ = PluginKit.shared.callAndWait("host.room.leave", ["file": f], timeout: 5) }
        }
        let file = canTrash ? d.savePath : nil
        if let k = docs.firstIndex(where: { $0 === d }) { docs.remove(at: k) }
        if docs.isEmpty { docs.append(IBDoc(settings: IBStore.shared.defaults)) }
        switchTo(min(current, docs.count - 1))
        guard let f = file else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = PluginKit.shared.callAndWait("host.files.trash", ["paths": [f]], timeout: 60)
            let ok = (r.result?["done"] as? [String] ?? []).count == 1
            DispatchQueue.main.async { [weak self] in
                if !ok { PluginKit.shared.log("W-IB-6 InstaBinder: a cancelled binder's working file could not go to the Trash", warn: true) }
                self?.statusLabel.stringValue = ok ? "Binder cancelled: its working file is in the Trash." : "Binder closed; its working file could not go to the Trash (nothing was lost)."
            }
        }
    }

    // MARK: Live Binder

    /// What Apply would do now (IBLive.plan): pages to export, PDFs to retire.
    fileprivate func livePlan(_ d: IBDoc) -> IBLivePlan {
        guard d.live != nil, !d.liveRecords.isEmpty else { return IBLivePlan() }
        let total = d.state.pageCount
        var fps: [String: String] = [:]
        for p in d.state.pages where !p.isMarker && d.liveRecords[p.id] != nil {
            fps[p.id] = IBLive.fingerprint(p, settings: d.settings, turns: d.state.turns, highlights: d.state.highlights,
                                           number: d.state.pageNumber(p.id), total: total)
        }
        return IBLive.plan(pages: d.state.pages, fingerprints: fps, records: d.liveRecords, forced: d.liveForced,
                           inFlight: d.liveInFlight, shots: { IBExport.shotsName($0) })
    }

    fileprivate func refreshLive() {
        guard !docs.isEmpty, let left = leftPane, let ms = mainScrollView else { return }
        let d = doc
        let show = d.live != nil
        if liveBar.isHidden == show {
            liveBar.isHidden = !show
            ms.frame = NSRect(x: 0, y: 0, width: left.bounds.width, height: left.bounds.height - 34 - (show ? 34 : 0))
        }
        let st = d.liveWatcher?.state ?? .stopped
        liveStartB.title = st == .paused ? "Resume" : "Start"
        liveStartB.isEnabled = st != .watching
        livePauseB.isEnabled = st == .watching
        liveStopB.isEnabled = st != .stopped
        liveMakeB.isEnabled = !d.liveRecords.isEmpty
        liveButton.title = st == .watching ? "Live: On" : st == .paused ? "Live: Paused" : "Live Binder"
        if let c = d.live {
            var t = (st == .watching ? "Watching " : st == .paused ? "Paused: " : "Stopped: ") + "\u{201C}\(IBNames.base(c.source))\u{201D} \u{2192} \u{201C}\(IBNames.base(c.dest))\u{201D}"
            t += " \u{00B7} \(d.liveRecords.count) PDF\(d.liveRecords.count == 1 ? "" : "s")"
            if !d.liveInFlight.isEmpty { t += " \u{00B7} \(d.liveInFlight.count) exporting" }
            let w = d.liveWatcher?.waiting ?? 0
            if w > 0 && st != .stopped { t += " \u{00B7} \(w) waiting to finish copying" }
            if d.liveCombining { t += " \u{00B7} combined updating" }
            else if d.liveCombinedTimer != nil { t += " \u{00B7} combined updates soon" }
            else if let at = d.liveCombinedAt {
                let f = DateFormatter()
                f.dateFormat = "HH:mm"
                t += " \u{00B7} combined \(f.string(from: at))"
            }
            if !d.liveNote.isEmpty { t += " \u{00B7} " + d.liveNote }
            liveLabel.stringValue = t
            liveLabel.toolTip = "Source: \(c.source)\nDestination: \(c.dest)\nA picture is used once it has not changed for \(Int(c.settle)) seconds and is complete."
        }
        let plan = livePlan(d)
        let applyTitle = "Apply (\(plan.count))"
        if applyButton.isHidden != (plan.count == 0) || applyButton.title != applyTitle {
            applyButton.isHidden = plan.count == 0
            applyButton.title = applyTitle
            IBTheme.style(applyButton)
        }
        for b in [liveButton, liveStartB, livePauseB, liveStopB, liveMakeB] { IBTheme.style(b) }   // the title's colour follows isEnabled
        layoutTopBar()
        let running = docs.contains { ($0.liveWatcher?.state ?? .stopped) != .stopped }
        if running && liveTimer == nil {
            liveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshLive() }
        } else if !running {
            liveTimer?.invalidate()
            liveTimer = nil
        }
    }

    /// The set-up: source folder, destination folder, how long a picture must stay unchanged, subfolders.
    fileprivate func askLiveConfig(_ c0: IBLiveConfig) -> IBLiveConfig? {
        var c = c0
        while true {
            let a = PluginAlert()
            a.messageText = "Live Binder"
            a.informativeText = "Each new picture in the source folder becomes a page of this binder as soon as it has finished copying, and its PDF is exported into the destination folder at once. Pictures already in the folder when you press Start are left out. An edited page waits for Apply: its new PDF gets _R, _RA \u{2026} and the one it replaces goes into z_Previous Versions."
            let v = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: 128))
            func lab(_ s: String, _ y: CGFloat, bold: Bool = false, x: CGFloat = 0, w: CGFloat = 90) -> NSTextField {
                let l = NSTextField(labelWithString: s)
                l.frame = NSRect(x: x, y: y, width: w, height: 18)
                if bold { l.font = NSFont.boldSystemFont(ofSize: 12) }
                l.lineBreakMode = .byTruncatingMiddle
                v.addSubview(l)
                return l
            }
            _ = lab("Source", 104, bold: true)
            _ = lab(c.source.isEmpty ? "not chosen" : c.source, 104, x: 90, w: 380)
            _ = lab("Destination", 74, bold: true)
            _ = lab(c.dest.isEmpty ? "not chosen" : c.dest, 74, x: 90, w: 380)
            _ = lab("Wait", 40, bold: true)
            let settle = NSTextField(string: String(Int(c.settle)))
            settle.frame = NSRect(x: 90, y: 38, width: 50, height: 22)
            v.addSubview(settle)
            _ = lab("seconds after a picture stops changing", 40, x: 146, w: 300)
            let sub = NSButton(checkboxWithTitle: "Also watch the folders inside the source folder", target: nil, action: nil)
            sub.frame = NSRect(x: 88, y: 8, width: 360, height: 20)
            sub.state = c.subfolders ? .on : .off
            v.addSubview(sub)
            a.accessoryView = v
            // alpha.135 (user: the Choose buttons could not be clicked): the folders are chosen with the dialog's own
            // buttons; the dialog closes, PhotoLab's folder chooser opens, and the dialog comes back with the folder.
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Choose Source\u{2026}")
            a.addButton(withTitle: "Choose Destination\u{2026}")
            let answer = a.runModal().rawValue
            c.settle = max(2, min(300, Double(settle.stringValue.trimmingCharacters(in: .whitespaces)) ?? 5))
            c.subfolders = sub.state == .on
            if answer == 1002 || answer == 1003 {
                let isSource = answer == 1002
                let r = PluginKit.shared.choose(["title": isSource ? "Live Binder: Source Folder" : "Live Binder: Destination Folder", "prompt": "Choose",
                                                 "message": isSource ? "The folder new pictures arrive in" : "Where the PDFs go",
                                                 "files": false, "folders": true, "start": isSource ? c.source : c.dest])
                if let f = r.first { if isSource { c.source = f } else { c.dest = f } }
                continue
            }
            if answer != 1000 { return nil }
            let s = (c.source as NSString).standardizingPath, d = (c.dest as NSString).standardizingPath
            var problem: String? = nil
            if c.source.isEmpty || c.dest.isEmpty { problem = "Choose both a source folder and a destination folder." }
            else if s == d { problem = "The destination must be another folder than the source." }
            else if c.subfolders && d.hasPrefix(s + "/") { problem = "The destination is inside the source folder: with its folders watched too, the PDFs would come back as pictures. Untick the subfolders or choose another destination." }
            guard let p = problem else { return c }
            let e = PluginAlert()
            e.messageText = "Live Binder isn't set up yet"
            e.informativeText = p
            e.alertStyle = .warning
            e.runModal()
        }
    }

    /// The Live Binder button and the bar's Settings: the set-up of this binder.
    @objc fileprivate func liveSettings(_ sender: Any?) {
        window.makeFirstResponder(nil)
        let d = doc
        if let r = d.readOnly, !d.writable { NSSound.beep(); statusLabel.stringValue = r; return }
        let start = d.live ?? IBLiveConfig(json: IBStore.shared.liveDefaults) ?? IBLiveConfig()
        guard let c = askLiveConfig(start) else { return }
        guard docs.contains(where: { $0 === d }) else { return }
        if c != d.live, let w = d.liveWatcher, w.state != .stopped {
            w.stop()
            d.liveWatcher = nil
            d.liveNote = "set up again: press Start"
        }
        d.live = c
        IBStore.shared.liveDefaults = c.json
        IBStore.shared.saveSettings()
        d.dirty = true
        scheduleSave(d)
        refreshLive()
    }

    @objc fileprivate func liveStart(_ sender: Any?) {
        let d = doc
        guard let c = d.live else { liveSettings(nil); return }
        if let r = d.readOnly, !d.writable { NSSound.beep(); statusLabel.stringValue = r; return }
        guard needInDesign() else { return }
        // alpha.142: the folders are checked off the main thread (they may be on a share)
        if sender as? String != "checked" {
            liveFoldersMissing(c) { [weak self, weak d] missing in
                guard let s = self, let d = d, s.docs.contains(where: { $0 === d }) else { return }
                if let (f, what) = missing {
                    let a = PluginAlert()
                    a.messageText = "The \(what) folder isn't available"
                    a.informativeText = "\(f)\n\nIs its drive connected? Live Binder did not start; nothing was changed."
                    a.alertStyle = .warning
                    a.runModal()
                    return
                }
                if d === s.doc { s.liveStart("checked") } else { s.startWatcher(d, known: d.state.allImages) }
            }
            return
        }
        startWatcher(d, known: d.state.allImages)
    }

    /// The first of the source and destination folders that isn't there (checked on a background thread).
    fileprivate func liveFoldersMissing(_ c: IBLiveConfig, _ done: @escaping ((String, String)?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var missing: (String, String)?
            for (f, what) in [(c.source, "source"), (c.dest, "destination")] {
                var isDir: ObjCBool = false
                if !(FileManager.default.fileExists(atPath: f, isDirectory: &isDir) && isDir.boolValue) { missing = (f, what); break }
            }
            DispatchQueue.main.async { done(missing) }
        }
    }

    fileprivate func startWatcher(_ d: IBDoc, known: Set<String>) {
        guard let c = d.live else { return }
        let w: IBLiveWatcher
        if let have = d.liveWatcher { w = have } else {
            w = IBLiveWatcher(config: c)
            w.onStable = { [weak self, weak d] path, _ in
                guard let s = self, let dd = d else { return }
                s.livePicture(dd, path)
            }
            w.onNote = { [weak self, weak d] note in
                guard let dd = d else { return }
                dd.liveNote = note
                self?.refreshLive()
            }
            d.liveWatcher = w
        }
        d.liveNote = ""
        w.start(known: known)
        PluginKit.shared.log("IB-LIVE-1 InstaBinder: Live Binder started")
        scheduleSave(d)
        refreshLive()
    }

    @objc fileprivate func livePause(_ sender: Any?) {
        doc.liveWatcher?.pause()
        doc.liveNote = "new pictures wait until Resume"
        refreshLive()
    }

    @objc fileprivate func liveStop(_ sender: Any?) {
        if let w = doc.liveWatcher { doc.liveKnown.formUnion(w.known) }
        doc.liveWatcher?.stop()
        doc.liveWatcher = nil
        scheduleSave(doc)
        doc.liveNote = ""
        PluginKit.shared.log("IB-LIVE-2 InstaBinder: Live Binder stopped")
        refreshLive()
    }

    /// A change on another binder than the one shown (Live Binder adds pages to its own binder).
    fileprivate func changeDoc(_ d: IBDoc, _ name: String, _ f: (IBDoc) -> Void) {
        if d === doc { change(name, tools: true, f); return }
        if d.readOnly != nil && !d.writable { return }
        let before: Snapshot = (d.state, d.settings)
        f(d)
        if d.state == before.state && d.settings == before.settings { return }
        _ = registerUndo(d, before, name)
        changed(d, tools: false)
    }

    /// A picture in the source folder is complete: a new page, exported at once; a picture already in the binder
    /// that changed: drawn again, and its page waits for Apply.
    fileprivate func livePicture(_ d: IBDoc, _ path: String) {
        guard docs.contains(where: { $0 === d }), d.live != nil else { return }
        if let page = (d.state.pages + d.state.outs).first(where: { $0.images.contains(path) }) {
            IBPictures.shared.forget([path])
            scheduleRedraw()
            if d.liveRecords[page.id] != nil { d.liveForced.insert(page.id) }
            d.liveNote = "\(IBNames.base(path)) changed" + (d.liveRecords[page.id] != nil ? ": Apply exports its page again" : "")
            refreshLive()
            return
        }
        let page = IBPage(image: path)
        let had = !d.state.allImages.isEmpty
        changeDoc(d, "Live Binder: Add Picture") { doc in doc.state.insert([page], into: .main, at: doc.state.pages.count) }
        guard d.state.pages.contains(where: { $0.id == page.id }) else { return }
        if !had && d.exportName.isEmpty {
            d.exportName = d.defaultName
            if d === doc { refreshExportTools() }
        }
        if d === doc { mainGrid.select([page.id], scrollTo: page.id) }
        d.liveNote = ""
        liveExport(d, [page.id], source: path)          // its export brings the combined files up to date
    }

    /// Apply: the edited pages' new PDFs.
    @objc fileprivate func liveApply(_ sender: Any?) {
        window.makeFirstResponder(nil)
        let d = doc
        let plan = livePlan(d)
        if plan.count == 0 { refreshLive(); return }
        if !plan.exports.isEmpty { guard needInDesign() else { return } }
        // alpha.136 (user): PDFs of pages that are gone (their picture went onto another page) go into
        // z_Previous Versions once this Apply's PDFs are made; if one is not made they stay, and Apply stays offered.
        let retire = plan.retire
        liveExport(d, plan.exports, fresh: plan.fresh) { [weak self, weak d] ok in
            guard let s = self, let d = d, ok else { return }
            for id in retire {
                guard let r = d.liveRecords[id], !d.state.pages.contains(where: { $0.id == id }) else { continue }
                d.liveRecords.removeValue(forKey: id)
                if !r.pdf.isEmpty { s.retireLivePDF(r.pdf) }
            }
            if !retire.isEmpty { d.dirty = true; s.scheduleSave(d); s.scheduleLiveCombined(d) }
            s.refreshLive()
        }
    }

    /// A PDF for each page (PDF only, into the destination folder): the first under "<File Name>_<shots>", each
    /// later one with the next revision ending; once it is made, the PDF it replaces goes into z_Previous Versions.
    fileprivate func liveExport(_ d: IBDoc, _ ids: [String], fresh: Set<String> = [], source: String? = nil, then: ((Bool) -> Void)? = nil) {
        guard let c = d.live else { then?(false); return }
        let idmlFolder = (c.dest as NSString).appendingPathComponent(IBLive.idmlFolder)
        if d.liveIDMLFolder == nil {
            // alpha.166: the hidden folder for the pages' IDMLs, made through PhotoLab before the first export
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
                let ok = PluginKit.shared.callAndWait("host.files.makeFolders", ["paths": [idmlFolder]], timeout: 120).result != nil
                if !ok { PluginKit.shared.log("W-IB-9 InstaBinder: the Live Binder's IDML folder could not be made; pages are exported without their IDML", warn: true) }
                DispatchQueue.main.async {
                    guard let s = self, let d = d else { then?(false); return }
                    d.liveIDMLFolder = ok
                    s.liveExport(d, ids, fresh: fresh, source: source, then: then)
                }
            }
            return
        }
        var pending = 0, allOK = true
        let total = d.state.pageCount
        let name = d.exportName.isEmpty ? d.defaultName : d.exportName
        var o = IBOutputs()
        o.indd = false; o.view = false; o.pdf = true
        // alpha.166 (user): each page's IDML too, hidden - the combined IDML is joined from them without InDesign
        o.idml = d.liveIDMLFolder == true
        o.idmlFolder = idmlFolder
        for id in ids {
            guard let page = d.state.pages.first(where: { $0.id == id }), !page.isMarker else { continue }
            let fp = IBLive.fingerprint(page, settings: d.settings, turns: d.state.turns, highlights: d.state.highlights,
                                        number: d.state.pageNumber(id), total: total)
            let old = d.liveRecords[id]
            let isFresh = old == nil || fresh.contains(id)          // other pictures than its PDF: a new name
            let base = isFresh ? name + "_" + IBExport.shotsName(page) : (old?.base ?? "")
            let rev = isFresh ? 0 : (old?.rev ?? -1) + 1
            let shown = page.images
            pending += 1
            let src = source ?? old?.source ?? ""
            d.liveInFlight.insert(id)
            d.liveForced.remove(id)
            let what = IBExport.shotsName(page)
            enqueueExport(d, pages: [page], sets: [IBExportSet(base: IBLive.name(base, rev: rev), pages: [page])], folder: c.dest, name: name,
                          outputs: o, title: (old == nil ? "Live: " : "Live revision: ") + what, live: true) { [weak self, weak d] rep in
                guard let s = self, let d = d else { return }
                d.liveInFlight.remove(id)
                if let pdf = rep.made.first(where: { $0.lowercased().hasSuffix(".pdf") }) {
                    var rec = IBLiveRecord(base: base, rev: rev, pdf: pdf, fingerprint: fp, source: src, images: shown)
                    rec.idml = rep.made.first(where: { $0.lowercased().hasSuffix(".idml") }) ?? ""
                    d.liveRecords[id] = rec
                    d.liveExported += 1
                    if let prev = old?.pdf, !prev.isEmpty, prev != pdf { s.retireLivePDF(prev) }
                    if let prevIDML = old?.idml, !prevIDML.isEmpty, prevIDML != rec.idml { s.trashLiveIDML(prevIDML) }
                    d.dirty = true
                    s.scheduleSave(d)
                    s.scheduleLiveCombined(d)          // alpha.166: the combined PDF + IDML follow, without InDesign
                } else {
                    if old != nil { d.liveForced.insert(id) }          // Apply stays offered
                    d.liveNote = "the PDF of \(what) was not made" + (rep.failed.first.map { ": " + $0.why } ?? "")
                    allOK = false
                }
                pending -= 1
                if pending == 0 { then?(allOK) }
                s.refreshLive()
            }
        }
        if pending == 0 { then?(true) }
        refreshLive()
    }

    // MARK: Live Binder - the combined files (alpha.142, user)

    /// The combined PDF + IDML follow the pages' exports: 20 seconds after the last one.
    fileprivate func scheduleLiveCombined(_ d: IBDoc) {
        d.liveCombinedTimer?.invalidate()
        let t = Timer(timeInterval: IBLive.combinedQuiet, repeats: false) { [weak self, weak d] _ in
            guard let s = self, let d = d else { return }
            d.liveCombinedTimer = nil
            s.liveCombined(d)
        }
        RunLoop.main.add(t, forMode: .common)
        d.liveCombinedTimer = t
        refreshLive()
    }

    /// alpha.166 (user: "the automatic upkeep of the full binder will at times block the individual exports, and
    /// those shouldn't be delayed ever"): the combined "<File Name>.pdf" is every page's latest PDF put together by
    /// PhotoLab, and "<File Name>.idml" is joined here from the pages' own IDMLs - InDesign is not asked, so page
    /// exports never wait for them. Each replaces the one before (that one goes to the Trash once the new one is in
    /// place). Made off the main thread, one at a time; a request meanwhile makes it again once it is done.
    /// `then`: (combined PDF, combined IDML, notes) once made.
    fileprivate func liveCombined(_ d: IBDoc, then: ((String?, String?, String) -> Void)? = nil) {
        d.liveCombinedTimer?.invalidate()
        d.liveCombinedTimer = nil
        guard let c = d.live else { then?(nil, nil, "not a Live Binder"); return }
        if d.liveCombining {
            d.liveCombineAgain = true
            if let t = then { d.liveCombineWaiters.append(t) }
            refreshLive()
            return
        }
        guard let src = IBLive.combinedSources(pages: d.state.pages, records: d.liveRecords) else {
            // a page is still being exported (its export brings this back) or none has a PDF yet
            then?(nil, nil, d.liveInFlight.isEmpty ? "no page has a PDF yet" : "pages are still being exported - try again in a moment")
            refreshLive()
            return
        }
        d.liveCombining = true
        let name = d.exportName.isEmpty ? d.defaultName : d.exportName
        let folder = c.dest, label = liveLabel(d)
        IBLiveCombine.queue.async { [weak self] in
            var notes: [String] = []
            let pr = PluginKit.shared.callAndWait("host.pdf.combine", ["sources": src.pdfs, "folder": folder, "name": name + ".pdf", "replace": true], timeout: 3600)
            let pdf = pr.result?["path"] as? String
            if pdf == nil { notes.append("the combined PDF was not made: " + (pr.message ?? "no answer from PhotoLab")) }
            else if let n = pr.result?["note"] as? String, !n.isEmpty { notes.append(n) }
            var idml: String?
            if let list = src.idmls {
                let pages = list.compactMap { IBLiveCombine.pages.entries($0) }
                IBLiveCombine.pages.keepOnly(Set(list))
                if pages.count == list.count {
                    let m = IBIDML.merge(pages, label: label)
                    if let data = m.data {
                        let wr = PluginKit.shared.callAndWait("host.files.writeNew", ["folder": folder, "name": name + ".idml", "data": data.base64EncodedString(),
                                                                                    "replace": true], timeout: 600)
                        idml = wr.result?["path"] as? String
                        if idml == nil { notes.append("the combined IDML was not saved: " + (wr.message ?? "no answer from PhotoLab")) }
                        else if let n = wr.result?["note"] as? String, !n.isEmpty { notes.append(n) }
                    } else {
                        notes.append("the combined IDML was not made: " + (m.problem ?? "unknown"))
                        PluginKit.shared.log("W-IB-10 InstaBinder: the combined IDML could not be joined", warn: true)
                    }
                } else {
                    notes.append("the combined IDML was not made: a page's IDML could not be read")
                }
            } else {
                notes.append("no combined IDML: pages exported before alpha.166 have no IDML of their own (Apply them, or export the binder by hand)")
            }
            PluginKit.shared.foldersChanged([folder])
            DispatchQueue.main.async {
                d.liveCombining = false
                if pdf != nil { d.liveCombinedAt = Date() }
                if !notes.isEmpty { d.liveNote = notes[0] }
                let note = notes.joined(separator: "; ")
                then?(pdf, idml, note)
                let waiters = d.liveCombineWaiters
                d.liveCombineWaiters = []
                if d.liveCombineAgain {
                    d.liveCombineAgain = false
                    self?.liveCombined(d) { p, i, n in for w in waiters { w(p, i, n) } }
                } else {
                    for w in waiters { w(pdf, idml, note) }
                }
                self?.refreshLive()
            }
        }
        refreshLive()
    }

    /// The binder as InstaBinder keeps it, for the combined IDML's label (reopening the .indd made from it).
    private func liveLabel(_ d: IBDoc) -> String {
        var f = IBBinderFile()
        f.name = d.name.isEmpty ? (d.exportName.isEmpty ? d.defaultName : d.exportName) : d.name
        f.settings = d.settings
        f.state.pages = d.state.pages
        f.state.turns = d.state.turns
        f.state.highlights = d.state.highlights
        f.exportName = d.exportName
        f.exportFolder = d.exportFolder
        for p in d.state.pages { for img in p.images { if let a = IBPictures.shared.aspect(img) { f.aspects[img] = a } } }
        return f.data().flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// A page IDML a newer revision replaces: to the Trash (it is InstaBinder's own, hidden).
    fileprivate func trashLiveIDML(_ path: String) {
        DispatchQueue.global(qos: .utility).async {
            guard FileManager.default.fileExists(atPath: path) else { return }
            if PluginKit.shared.callAndWait("host.files.trash", ["paths": [path]], timeout: 120).result == nil {
                PluginKit.shared.log("W-IB-11 InstaBinder: an earlier page IDML could not go to the Trash (it stays)", warn: true)
            }
        }
    }

    /// Make Combined Binder (alpha.166, user): the combined PDF + IDML brought up to date now, then InDesign opens
    /// the IDML and saves it as "<File Name>.indd" (no page is laid out again); the .indd it replaces goes into
    /// z_Previous Versions. The only InDesign work of a Live Binder that is not a page - and only on this click.
    @objc fileprivate func liveMake(_ sender: Any?) {
        window.makeFirstResponder(nil)
        let d = doc
        guard d.live != nil else { return }
        let plan = livePlan(d)
        if plan.count > 0 {
            let a = PluginAlert()
            a.messageText = "\(plan.count) page\(plan.count == 1 ? " has" : "s have") changed since \(plan.count == 1 ? "its" : "their") PDF"
            a.informativeText = "Apply exports them first. Make the combined binder from the PDFs as they are now?"
            a.addButton(withTitle: "Make Anyway")
            a.addButton(withTitle: "Cancel")
            if a.runModal().rawValue != 1000 { return }
        }
        guard needInDesign() else { return }
        makeCombined(d)
    }

    fileprivate func makeCombined(_ d: IBDoc) {
        guard let c = d.live else { return }
        let name = d.exportName.isEmpty ? d.defaultName : d.exportName
        let folder = c.dest, pages = d.state.pageCount
        d.liveNote = "making the combined binder"
        refreshLive()
        liveCombined(d) { [weak self] _, idml, note in
            guard let s = self else { return }
            guard let idml = idml else {
                d.liveNote = "the combined binder was not made: " + (note.isEmpty ? "no combined IDML" : note)
                s.refreshLive()
                return
            }
            let env = s.engine()
            let job = IBExportJob(title: "Combined binder \u{2192} " + name + ".indd")
            job.docPages = [max(1, pages)]
            job.work = { [weak s] job in
                DispatchQueue.main.async { job.detail = "InDesign is saving it"; s?.refreshQueue() }
                let base = IBExport.freeBase(name, folder: folder, exists: { FileManager.default.fileExists(atPath: $0) && !$0.lowercased().hasSuffix(".pdf") && !$0.lowercased().hasSuffix(".idml") })
                let indd = (folder as NSString).appendingPathComponent(base + ".indd")
                let r = env.run(["action": "save_idml", "idml": idml, "indd": indd], timeout: 600 + 3 * Double(pages))
                let ok = (r.result?["ok"] as? Bool) == true
                let why = (r.result?["error"] as? String) ?? r.error ?? "InDesign gave no answer"
                DispatchQueue.main.async {
                    guard let s = s else { return }
                    job.state = ok ? .done : .failed
                    job.detail = ok ? "saved" : why
                    s.lastFinished = ((ok ? "Saved 100 % \u{2014} " : "Not saved \u{2014} ") + job.title, Date())
                    s.refreshQueue()
                    s.runNextJob()
                    PluginKit.shared.foldersChanged([folder])
                    if ok {
                        s.swapLiveCombined([indd], name: name, folder: folder) { _ in
                            d.liveNote = "combined binder made"
                            s.refreshLive()
                        }
                    } else {
                        d.liveNote = "InDesign could not save the combined binder: " + why
                        s.refreshLive()
                    }
                }
            }
            s.exportJobs.append(job)
            s.refreshQueue()
            s.runNextJob()
        }
    }

    /// The new combined files take the binder's name: the ones they replace go into z_Previous Versions first
    /// (a free name there), then the new ones are renamed (they were made under a free name: "<name>_R").
    /// Through PhotoLab; never over a file. A step that fails leaves the files as they are (logged, nothing lost).
    fileprivate func swapLiveCombined(_ made: [String], name: String, folder: String, done: @escaping (Bool) -> Void) {
        let wanted = made.filter { $0.lowercased().hasSuffix(".pdf") || $0.lowercased().hasSuffix(".indd") }
        DispatchQueue.global(qos: .utility).async {
            var ok = !wanted.isEmpty
            for m in wanted {
                let ext = (m as NSString).pathExtension
                let target = (folder as NSString).appendingPathComponent(name + "." + ext)
                if m == target { continue }
                if FileManager.default.fileExists(atPath: target) {
                    let r = PluginKit.shared.callAndWait("host.files.moveTo", ["path": target, "folder": (folder as NSString).appendingPathComponent(IBLive.previous),
                                                                            "name": name + "." + ext], timeout: 600)
                    if r.result == nil {
                        PluginKit.shared.log("W-IB-7 InstaBinder: a replaced combined file could not go into z_Previous Versions; the new one keeps its own name", warn: true)
                        ok = false
                        continue
                    }
                }
                let r = PluginKit.shared.callAndWait("host.files.rename", ["path": m, "name": name + "." + ext], timeout: 120)
                if r.result == nil {
                    PluginKit.shared.log("W-IB-8 InstaBinder: a new combined file could not take the binder's name; it keeps its own", warn: true)
                    ok = false
                }
            }
            DispatchQueue.main.async { done(ok) }
        }
    }

    // MARK: Live Binder - Resume (alpha.142, user)

    /// A Live Binder that was watching when it was closed: Resume? The pictures that arrived meanwhile are listed
    /// (all ticked); the ticked ones become pages (and PDFs), the others are left out.
    fileprivate func offerLiveResume(_ d: IBDoc) {
        guard let c = d.live, docs.contains(where: { $0 === d }), d.liveWatcher == nil else { return }
        let known = d.liveKnown, inBinder = d.state.allImages
        statusLabel.stringValue = "Live Binder: looking for pictures that arrived while it was closed\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
            var isDir: ObjCBool = false
            let there = FileManager.default.fileExists(atPath: c.source, isDirectory: &isDir) && isDir.boolValue
            let found = there ? IBLive.scan(c) : [:]
            let arrived = IBLiveResume.arrived(found: found, known: known, inBinder: inBinder)
            DispatchQueue.main.async {
                guard let s = self, let d = d, s.docs.contains(where: { $0 === d }), d.liveWatcher == nil else { return }
                s.statusLabel.stringValue = ""
                if let i = s.docs.firstIndex(where: { $0 === d }), i != s.current { s.switchTo(i) }
                let a = PluginAlert()
                a.messageText = "Resume the Live Binder \u{201C}\(d.title)\u{201D}?"
                var boxes: [NSButton] = []
                if !there {
                    a.informativeText = "It was watching when it was closed, but its source folder isn't available now (is the drive connected?). Start it later from the Live bar."
                    a.addButton(withTitle: "OK")
                    a.runModal()
                    return
                }
                if arrived.isEmpty {
                    a.informativeText = "It was watching when it was closed. No new pictures arrived in its source folder since."
                } else {
                    a.informativeText = "It was watching when it was closed. \(arrived.count) picture\(arrived.count == 1 ? "" : "s") arrived in its source folder since. The ticked ones become pages and get their PDFs; the others are left out."
                    let rowH: CGFloat = 22
                    let list = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: CGFloat(arrived.count) * rowH + 4))
                    for (i, p) in arrived.enumerated() {
                        let b = NSButton(checkboxWithTitle: (p as NSString).lastPathComponent, target: nil, action: nil)
                        b.state = .on
                        b.toolTip = p
                        b.frame = NSRect(x: 4, y: list.bounds.height - CGFloat(i + 1) * rowH, width: 412, height: 20)
                        list.addSubview(b)
                        boxes.append(b)
                    }
                    let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: min(260, list.bounds.height + 4)))
                    sv.hasVerticalScroller = true
                    sv.borderType = .bezelBorder
                    sv.documentView = list
                    list.scroll(NSPoint(x: 0, y: list.bounds.height))
                    a.accessoryView = sv
                }
                a.addButton(withTitle: arrived.isEmpty ? "Resume" : "Add and Resume")
                a.addButton(withTitle: "Not Now")
                let r = a.runModal()
                if r != .alertFirstButtonReturn { s.refreshLive(); return }
                guard s.needInDesign() else { return }
                let chosen = zip(arrived, boxes).filter { $0.1.state == .on }.map { $0.0 }
                // the watcher starts with everything there now as its starting point; the ticked ones are added here
                s.startWatcher(d, known: d.state.allImages)
                for p in chosen { s.livePicture(d, p) }
                PluginKit.shared.log("IB-LIVE-3 InstaBinder: Live Binder resumed, \(chosen.count) of \(arrived.count) arrived pictures added")
            }
        }
    }

    /// Closing a Live Binder (alpha.136, user): tick the combined files of the whole binder to make - Combined PDF,
    /// Combined View PDF, Combined InDesign, Combined IDML - into its destination folder. Returns false for Cancel.
    /// The export goes through the queue and carries on after the binder is closed (it took its pages with it).
    fileprivate func askLiveCombined(_ d: IBDoc) -> Bool {
        guard d.live != nil else { return true }
        // alpha.166: the combined PDF and IDML are kept up to date as it goes; the InDesign file is made on request
        let a = PluginAlert()
        a.messageText = "Close the Live Binder \u{201C}\(d.title)\u{201D}"
        a.informativeText = "Its combined PDF and IDML in the destination folder are kept up to date. Make the combined binder (the InDesign file) before closing? It is made in the export queue; the bar at the bottom shows it."
        a.addButton(withTitle: "Make and Close")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Close")
        let r = a.runModal().rawValue
        if r == 1001 { return false }
        if r == 1002 { return true }
        if !needInDesign() { return false }
        makeCombined(d)
        return true
    }

    /// The PDF a new version replaces goes into z_Previous Versions beside it (through PhotoLab; never over a file).
    fileprivate func retireLivePDF(_ path: String) {
        let folder = (IBNames.folder(path) as NSString).appendingPathComponent(IBLive.previous)
        DispatchQueue.global(qos: .utility).async {
            guard FileManager.default.fileExists(atPath: path) else { return }
            let r = PluginKit.shared.callAndWait("host.files.moveTo", ["path": path, "folder": folder, "name": IBNames.base(path)], timeout: 600)
            if r.result == nil { PluginKit.shared.log("W-IB-5 InstaBinder: an earlier Live Binder PDF could not be moved into z_Previous Versions", warn: true) }
            PluginKit.shared.foldersChanged([IBNames.folder(path), folder])
        }
    }
}
