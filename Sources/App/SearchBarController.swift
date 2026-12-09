// SearchBarController.swift
// The search field (in the toolbar row) and the compact search bar shown under it while searching.

import AppKit

enum SearchScope: Int {
    case thisFolderOnly = 0, thisFolderAndSubfolders, selectedFolders, thisDrive, allLocalDrives, thisNetworkLocation, allLocations

    static let titles = ["This folder only", "This folder and subfolders", "Selected folders and subfolders",
                         "This drive", "All local drives", "This network location", "All locations (local and network)"]
}

// NSResponder (an NSObject) so the 10.13-style `override func controlTextDidChange` is modelled by the
// Linux type-check stand-ins too; nothing else changes.
extension NSTextField {
    /// alpha.130 (user: a search longer than the field was cut off - the end invisible and no way to move to
    /// it): one line that scrolls sideways with the cursor, never wrapped or cut.
    func scrollsSideways() {
        usesSingleLineMode = true
        maximumNumberOfLines = 1
        lineBreakMode = .byClipping
        cell?.wraps = false
        cell?.isScrollable = true
        cell?.lineBreakMode = .byClipping
        cell?.truncatesLastVisibleLine = false
    }
}

final class SearchBarController: NSResponder, NSSearchFieldDelegate {
    let field = NSSearchField(frame: NSRect(x: 0, y: 0, width: 220, height: 22))
    let bar = FillView()
    private(set) var heightConstraint: NSLayoutConstraint!
    private(set) var isShown = false
    private var expanded = false

    let scopePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let caseCheck = NSButton(checkboxWithTitle: "Match case", target: nil, action: nil)
    let systemCheck = NSButton(checkboxWithTitle: "Include System Files", target: nil, action: nil)
    let hiddenCheck = NSButton(checkboxWithTitle: "Hidden files", target: nil, action: nil)
    let indexCheck = NSButton(checkboxWithTitle: "Use index", target: nil, action: nil)
    private var moreButton: ThemedButton!
    private var goButton: ThemedButton!
    private let scopeLabel = makeLabel("Search:")

    let kindPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let allAnyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let extField = NSTextField(frame: NSRect(x: 0, y: 0, width: 110, height: 22))
    let minSizeField = NSTextField(frame: NSRect(x: 0, y: 0, width: 60, height: 22))
    let maxSizeField = NSTextField(frame: NSRect(x: 0, y: 0, width: 60, height: 22))
    let afterCheck = NSButton(checkboxWithTitle: "Modified after", target: nil, action: nil)
    let afterPicker = NSDatePicker()
    let beforeCheck = NSButton(checkboxWithTitle: "before", target: nil, action: nil)
    let beforePicker = NSDatePicker()
    let folderField = NSTextField(frame: NSRect(x: 0, y: 0, width: 110, height: 22))
    let packagesCheck = NSButton(checkboxWithTitle: "Inside packages (.app etc.)", target: nil, action: nil)
    let linksCheck = NSButton(checkboxWithTitle: "Follow folder links", target: nil, action: nil)
    let insideMetaCheck = NSButton(checkboxWithTitle: "Picture metadata", target: nil, action: nil)
    let insideDocsCheck = NSButton(checkboxWithTitle: "Text in PDFs and documents", target: nil, action: nil)
    let excludeField = NSTextField(frame: NSRect(x: 0, y: 0, width: 140, height: 22))
    // alpha.78 (user): the criteria wrap onto the next line when the window is too narrow for a row
    private let flow = FlowRowsView()
    private var flowHeight: NSLayoutConstraint!
    private var labels: [NSTextField] = []

    /// alpha.136 (user): in Elvis the bar only shows what was searched for and a way back - the drive
    /// search's options (scope, kind, size, dates ...) don't apply there.
    private var normalRows: [[NSView]] = []
    private let elvisLabel = NSTextField(labelWithString: "")
    private var elvisBack: ThemedButton!
    private(set) var elvisMode = false
    /// alpha.138 (user): Elvis results in Elvis's order, Imported (newest first) unless another is picked.
    private let elvisSortMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    private var elvisSort = ElvisCatalog.defaultSort
    var onElvisSort: ((String) -> Void)?

    func setElvisSort(_ s: String) {
        elvisSort = s
        ElvisSortMenu.fill(elvisSortMenu, current: s, relevance: true, target: self, pick: #selector(elvisSortPicked(_:)))
    }

    @objc private func elvisSortPicked(_ sender: NSMenuItem) {
        guard let v = ElvisSortMenu.picked(sender, current: elvisSort) else { return }
        setElvisSort(v)
        onElvisSort?(v)
    }

    var onSearch: (() -> Void)?
    var onStop: (() -> Void)?
    var onClear: (() -> Void)?
    /// Typing in the field (each change). The pane shows the bar as soon as there is text.
    var onTextChanged: ((String) -> Void)?
    /// A search has run since the bar appeared (button says "Search Again" instead of "Search").
    private var searchedOnce = false

    var running = false {
        didSet {
            if running { searchedOnce = true }
            updateGoButton()
        }
    }

    override init() {
        super.init()
        field.placeholderString = "Search"
        field.scrollsSideways()
        field.sendsWholeSearchString = true
        field.sendsSearchStringImmediately = false
        field.target = self
        field.action = #selector(fieldAction(_:))
        field.delegate = self

        scopePopup.addItems(withTitles: SearchScope.titles)
        scopePopup.selectItem(at: SearchScope.thisFolderAndSubfolders.rawValue)
        modePopup.addItems(withTitles: NameMode.titles)
        kindPopup.addItems(withTitles: ["Files and folders", "Files only", "Folders only"])
        allAnyPopup.addItems(withTitles: ["Match all conditions", "Match any condition"])
        extField.placeholderString = "nef, dng, jpg"
        minSizeField.placeholderString = "min MB"
        maxSizeField.placeholderString = "max MB"
        folderField.placeholderString = "folder name"
        for p in [afterPicker, beforePicker] {
            // Text field with stepper is the default style. Year-month-day is 0x00E0 (same in every SDK).
            p.datePickerElements = NSDatePicker.ElementFlags(rawValue: 0x00E0)
            p.dateValue = Date()
        }
        systemCheck.toolTip = "Also search system folders such as /System, /Library and /usr. Folders protected by macOS are reported, never bypassed."
        hiddenCheck.toolTip = "Also search hidden files and folders (names starting with a dot, or marked hidden)."
        indexCheck.state = .on
        indexCheck.toolTip = "Use search indexes where you have set them up (Settings > Search Index). Changed folders are always re-read; untick to read every folder directly."
        packagesCheck.toolTip = "Look inside applications and other package folders."
        insideMetaCheck.toolTip = "Also find pictures whose metadata contains the search text: caption, headline, keywords, title, photographer, copyright, place, camera, lens (in the picture and its XMP sidecar). Only the metadata part of each picture is read."
        insideDocsCheck.toolTip = "Also find PDFs and text documents (txt, csv, rtf, html, xml, md, log ...) whose text contains the search text. Word and Pages files are not read."
        for f in [extField, minSizeField, maxSizeField, folderField] { f.scrollsSideways() }
        excludeField.placeholderString = "text"
        excludeField.scrollsSideways()
        excludeField.toolTip = "Leave out files whose contents contain this text (in the kinds ticked; both kinds if none is ticked)."
        insideMetaCheck.target = self
        insideMetaCheck.action = #selector(insideChanged(_:))
        insideDocsCheck.target = self
        insideDocsCheck.action = #selector(insideChanged(_:))
        linksCheck.toolTip = "Follow symbolic links to folders. Loops are detected and each folder is searched only once."

        moreButton = makeButton("More \u{25BE}", self, #selector(toggleMore(_:)), tip: "More search criteria")
        goButton = makeButton("Search", self, #selector(goClicked(_:)), tip: "Run the search again / Stop")
        goButton.isAccent = true

        let kindL = makeLabel("Kind:"), extL = makeLabel("Extensions:"), sizeL = makeLabel("Size:"), toL = makeLabel("to")
        let inL = makeLabel("In folders named:")
        let insideL = makeLabel("Look inside:")
        let excludeL = makeLabel("but not files containing:")
        labels = [scopeLabel, kindL, extL, sizeL, toL, inL, insideL, excludeL]
        excludeField.translatesAutoresizingMaskIntoConstraints = false
        excludeField.widthAnchor.constraint(equalToConstant: 140).isActive = true
        excludeField.target = self
        excludeField.action = #selector(goClicked(_:))
        for f in [extField, minSizeField, maxSizeField, folderField] {
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: f === extField || f === folderField ? 110 : 64).isActive = true
            f.target = self
            f.action = #selector(goClicked(_:))
        }
        // Each group stays together (a label with its control); a row's groups wrap when the bar is narrow.
        func g(_ v: [NSView]) -> NSView {
            if v.count == 1 { return v[0] }
            let s = NSStackView(views: v)
            s.orientation = .horizontal
            s.spacing = 6
            return s
        }
        flow.rows = [
            [g([scopeLabel, scopePopup]), modePopup, caseCheck, systemCheck, hiddenCheck, indexCheck, g([moreButton, goButton])],
            [g([kindL, kindPopup]), g([extL, extField]), g([sizeL, minSizeField, toL, maxSizeField]), g([inL, folderField])],
            [g([afterCheck, afterPicker]), g([beforeCheck, beforePicker]), packagesCheck, linksCheck, allAnyPopup],
            [g([insideL, insideMetaCheck, insideDocsCheck]), g([excludeL, excludeField])],
        ]
        flow.hiddenRows = [1, 2, 3]
        normalRows = flow.rows
        elvisBack = makeButton("\u{2715} Back to the folder", self, #selector(elvisBackClicked(_:)), tip: "Leave the search results")
        elvisSortMenu.bezelStyle = .texturedRounded
        elvisSortMenu.controlSize = .small
        elvisSortMenu.font = NSFont.systemFont(ofSize: 11)
        setElvisSort(elvisSort)
        elvisLabel.lineBreakMode = .byTruncatingTail
        elvisLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        flow.onHeight = { [weak self] _ in self?.fitHeight() }
        bar.addSubview(flow)
        flow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            flow.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
            flow.topAnchor.constraint(equalTo: bar.topAnchor, constant: 5),
            flow.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
        ])
        flowHeight = flow.heightAnchor.constraint(equalToConstant: 24)
        flowHeight.isActive = true
        heightConstraint = bar.heightAnchor.constraint(equalToConstant: 0)
        bar.isHidden = true
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        bar.fillColor = tm.sidebar
        bar.bottomLine = tm.separator
        for l in labels {
            l.textColor = tm.secondaryText
            l.font = tm.smallFont
        }
        elvisLabel.textColor = tm.text
        elvisLabel.font = tm.smallFont
        moreButton.applyTheme(expanded ? "Fewer \u{25B4}" : "More \u{25BE}")
        updateGoButton()
    }

    private func updateGoButton() {
        goButton.applyTheme(running ? "Stop" : (searchedOnce ? "Search Again" : "Search"))
    }

    /// Elvis: the bar with the search term only.
    func showElvis(_ term: String) {
        elvisLabel.stringValue = "Elvis search: \u{201C}\(term)\u{201D}"
        elvisLabel.sizeToFit()
        if !elvisMode {
            elvisMode = true
            flow.rows = [[elvisLabel, elvisSortMenu, elvisBack]]
            flow.hiddenRows = []
            elvisBack.applyTheme("\u{2715} Back to the folder")
        }
        show(true)
    }

    @objc private func elvisBackClicked(_ sender: Any?) { onClear?() }

    func show(_ yes: Bool) {
        if !yes { searchedOnce = false }
        if !yes && elvisMode {
            elvisMode = false
            flow.rows = normalRows
            flow.hiddenRows = expanded ? [] : [1, 2, 3]
        }
        isShown = yes
        bar.isHidden = !yes
        fitHeight()
    }

    /// The bar is as tall as its rows need at its present width.
    private func fitHeight() {
        if abs(flowHeight.constant - flow.neededHeight) > 0.5 { flowHeight.constant = flow.neededHeight }
        let h = isShown ? flow.neededHeight + 10 : 0
        if abs(heightConstraint.constant - h) > 0.5 { heightConstraint.constant = h }
    }

    /// Looking inside reads files: say so where the user ticks it.
    @objc private func insideChanged(_ sender: Any?) {
        let on = insideMetaCheck.state == .on || insideDocsCheck.state == .on
        indexCheck.toolTip = on ? "Indexes find the files; their contents are always read from the disk (slower on network shares)." : "Use search indexes where you have set them up (Settings > Search Index). Changed folders are always re-read; untick to read every folder directly."
    }

    @objc private func toggleMore(_ sender: Any?) {
        expanded = !expanded
        flow.hiddenRows = expanded ? [] : [1, 2, 3]
        applyTheme()
        show(isShown)
    }

    @objc private func goClicked(_ sender: Any?) {
        if running {
            onStop?()
        } else {
            onSearch?()
        }
    }

    @objc private func fieldAction(_ sender: NSSearchField) {
        if sender.stringValue.isEmpty {
            onClear?()
        } else {
            onSearch?()
        }
    }

    var useIndex: Bool { return indexCheck.state == .on }

    var scope: SearchScope {
        return SearchScope(rawValue: scopePopup.indexOfSelectedItem) ?? .thisFolderAndSubfolders
    }

    func setScope(_ s: SearchScope) {
        scopePopup.selectItem(at: s.rawValue)
    }

    private func megabytes(_ f: NSTextField) -> Int64? {
        let t = f.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty, let v = Double(t), v >= 0 else { return nil }
        return Int64(v * 1_000_000)
    }

    /// The query as set in the controls.
    func query() -> SearchQuery {
        var q = SearchQuery()
        q.text = field.stringValue
        q.mode = NameMode(rawValue: modePopup.indexOfSelectedItem) ?? .contains
        q.caseSensitive = caseCheck.state == .on
        q.includeSystem = systemCheck.state == .on
        q.includeHidden = hiddenCheck.state == .on
        q.recursive = scope != .thisFolderOnly
        if expanded {
            q.kind = KindFilter(rawValue: kindPopup.indexOfSelectedItem) ?? .any
            q.extensions = SearchQuery.parseExtensions(extField.stringValue)
            q.minSize = megabytes(minSizeField)
            q.maxSize = megabytes(maxSizeField)
            if afterCheck.state == .on { q.modifiedAfter = afterPicker.dateValue.timeIntervalSince1970 }
            if beforeCheck.state == .on { q.modifiedBefore = beforePicker.dateValue.timeIntervalSince1970 }
            q.folderNameContains = folderField.stringValue.trimmingCharacters(in: .whitespaces)
            q.includePackages = packagesCheck.state == .on
            q.followLinks = linksCheck.state == .on
            q.matchAll = allAnyPopup.indexOfSelectedItem == 0
            var inside: InsideScope = []
            if insideMetaCheck.state == .on { inside.insert(.metadata) }
            if insideDocsCheck.state == .on { inside.insert(.documents) }
            q.lookInside = inside
            q.excludeInsideText = excludeField.stringValue.trimmingCharacters(in: .whitespaces)
        }
        return q
    }

    // Informal NSObject method in the 10.13 SDK (needs `override`); a protocol method in later SDKs.
    #if swift(>=4.2)
    func controlTextDidChange(_ obj: Notification) {
        onTextChanged?(field.stringValue)
    }
    #else
    override func controlTextDidChange(_ obj: Notification) {
        onTextChanged?(field.stringValue)
    }
    #endif

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === field && commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            field.stringValue = ""
            onClear?()
            return true
        }
        return false
    }
}

/// alpha.78: rows of controls that wrap - each row starts on a new line, and its items move to the next
/// line when the width runs out (an item never shrinks). Laid out by hand; `neededHeight` is the height at
/// the present width, `onHeight` tells when it changes.
final class FlowRowsView: NSView {
    var rows: [[NSView]] = [] {
        didSet {
            for v in subviews { v.removeFromSuperview() }
            for r in rows { for v in r { v.translatesAutoresizingMaskIntoConstraints = true; addSubview(v) } }
            needsLayout = true
        }
    }
    var hiddenRows: Set<Int> = [] { didSet { needsLayout = true; layoutSubtreeIfNeeded() } }
    var onHeight: ((CGFloat) -> Void)?
    var hGap: CGFloat = 10
    var vGap: CGFloat = 6
    private(set) var neededHeight: CGFloat = 24

    override var isFlipped: Bool { return true }

    override func layout() {
        super.layout()
        let w = max(bounds.width, 100)
        var y: CGFloat = 0
        var any = false
        for (i, r) in rows.enumerated() {
            let hide = hiddenRows.contains(i)
            for v in r { v.isHidden = hide }
            if hide { continue }
            if any { y += vGap }
            any = true
            var x: CGFloat = 0, lineH: CGFloat = 0
            var line: [NSView] = []
            func endLine() {
                // the items of a line centred on each other
                for v in line { v.frame.origin.y = y + floor((lineH - v.frame.height) / 2) }
                line.removeAll()
            }
            for v in r {
                let s = v.fittingSize
                if x > 0 && x + s.width > w {
                    endLine()
                    y += lineH + vGap
                    x = 0
                    lineH = 0
                }
                lineH = max(lineH, s.height)
                v.frame = NSRect(x: x, y: y, width: s.width, height: s.height)
                line.append(v)
                x += s.width + hGap
            }
            endLine()
            y += lineH
        }
        let h = max(22, ceil(y))
        if abs(h - neededHeight) > 0.5 {
            neededHeight = h
            let cb = onHeight
            DispatchQueue.main.async { cb?(h) }
        }
    }
}

