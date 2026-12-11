// PhotoBar.swift
// The bar above the thumbnails: size slider (thumbnail and photography views) and, in photography
// mode, the filters and photo tools.
// 0.17 filters: file types present in the folder (menu), star rating (click the stars), Photo Mechanic
// colour classes (click the dots); camera or lens text. The sidecar filter is gone.

import AppKit

final class PhotoBar: FillView, NSTextFieldDelegate {
    let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// The extension of each Formats menu item after "All types".
    private var formatExts: [String] = []
    let stars = StarFilterView(frame: NSRect(x: 0, y: 0, width: 96, height: 18))
    let dots = ColorDotsFilterView(frame: NSRect(x: 0, y: 0, width: 9 * 15 + 4, height: 18))   // alpha.41: + "no colour"
    let textField = NSTextField(string: "")
    let sizeSlider = NSSlider(value: 160, minValue: 80, maxValue: 480, target: nil, action: nil)
    let status = makeLabel("")
    private var buttons: [NSButton] = []
    private var filterViews: [NSView] = []
    /// 0.18.16: the bar flows - its items go left to right and wrap onto more rows when the pane is
    /// narrow (0.18.15 and before: one row, the rest cut off). The pane gives it the height it asks for.
    private var items: [NSView] = []
    private var fixedWidth: [ObjectIdentifier: CGFloat] = [:]
    private(set) var neededHeight: CGFloat = 32
    var onHeightNeeded: ((CGFloat) -> Void)?

    var onFilterChanged: ((PhotoFilter) -> Void)?
    var onSizeChanged: ((CGFloat) -> Void)?
    var onContactSheet: (() -> Void)?
    var onCompare: (() -> Void)?
    /// Rate the selected pictures (0 = no rating, 1-5 stars).
    var onRate: ((Int) -> Void)?
    /// Photo Mechanic colour class for the selected pictures (0 = none, 1-8). 0.14.
    var onColorClass: ((Int) -> Void)?
    var onEditMetadata: (() -> Void)?
    var onMetadataTemplate: (() -> Void)?
    /// Include subfolders on/off (0.16).
    var onSubfolders: ((Bool) -> Void)?
    private let subfoldersButton = NSButton(checkboxWithTitle: "Subfolders", target: nil, action: nil)
    /// alpha.81 (user): read the whole folder again when coming back to a tab (off: only its date is checked).
    private let rescanButton = NSButton(checkboxWithTitle: "Auto rescan", target: nil, action: nil)
    private var rescanObserver: NSObjectProtocol?
    private let rateMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    /// alpha.35 (user): sort order of Photography mode (its own, as in Photo Mechanic).
    private let sortMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    var onSortChanged: (() -> Void)?
    /// alpha.73 (user: a new window or pane sorts by Name, whatever the others use): the Contact Sheet's
    /// order belongs to this pane, starting at File name.
    var sortKey: PhotoSortKey = .filename
    var sortDescending = false
    /// alpha.138 (user): in Elvis the Sort menu offers Elvis's orders (Elvis sorts, PhotoLab doesn't); nil
    /// elsewhere. The pane asks Elvis again when one is picked.
    private(set) var elvisSort: String? = nil
    var onElvisSort: ((String) -> Void)?

    /// alpha.154 (user: the Elvis Browser's top bar): Search for, stars, No Vault, Clear - in Elvis only. They
    /// narrow what the pane asks Elvis (its own stars: the picture filter's stay with the files on the drive).
    private let elvisForLabel = makeLabel("Search for")
    private let elvisKindPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let elvisStars = StarFilterView(frame: NSRect(x: 0, y: 0, width: 96, height: 18))
    private let elvisNoVault = NSButton(checkboxWithTitle: "No Vault", target: nil, action: nil)
    private let elvisClear = NSButton(title: "Clear", target: nil, action: nil)
    private var elvisViews: [NSView] { return [elvisForLabel, elvisKindPopup, elvisStars, elvisNoVault, elvisClear] }
    private var shownElvisFilter = ElvisFilter()
    var onElvisFilter: ((ElvisFilter) -> Void)?
    var onElvisClear: (() -> Void)?

    /// Show the pane's filters (no question is asked).
    func setElvisFilter(_ f: ElvisFilter) {
        shownElvisFilter = f
        elvisKindPopup.selectItem(at: f.kind)
        elvisStars.set(f.stars, exact: f.exactStars)
        elvisNoVault.state = f.noVault ? .on : .off
        let vault = Elvis.vaultFolder
        elvisNoVault.isEnabled = !vault.isEmpty
        elvisNoVault.toolTip = vault.isEmpty ? "Set the vault folder in Settings > Elvis first" : "Leave out everything in \(vault)"
    }

    @objc private func elvisFilterChanged(_ sender: Any?) {
        var f = shownElvisFilter
        f.kind = max(0, elvisKindPopup.indexOfSelectedItem)
        f.stars = elvisStars.value
        f.exactStars = elvisStars.exact
        f.noVault = elvisNoVault.state == .on
        if f == shownElvisFilter { return }
        shownElvisFilter = f
        onElvisFilter?(f)
    }

    @objc private func elvisClearClicked(_ sender: Any?) { onElvisClear?() }

    func setElvisSort(_ s: String?) {
        if s == elvisSort { return }
        elvisSort = s
        refreshSortMenu()
    }


    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder decoder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private func build() {
        formatPopup.addItem(withTitle: "All types")
        formatPopup.target = self
        formatPopup.action = #selector(filterChanged(_:))
        formatPopup.controlSize = .small
        formatPopup.font = NSFont.systemFont(ofSize: 11)
        formatPopup.toolTip = "Show one file type (only the types in this folder are listed)"
        for v in [stars, dots] as [NSView] { fixedWidth[ObjectIdentifier(v)] = v.frame.width }
        stars.onChange = { [weak self] in self?.filterChanged(nil) }
        dots.onChange = { [weak self] in self?.filterChanged(nil) }
        textField.placeholderString = "Camera or lens"
        textField.controlSize = .small
        textField.font = NSFont.systemFont(ofSize: 11)
        textField.delegate = self
        textField.target = self
        textField.action = #selector(filterChanged(_:))
        fixedWidth[ObjectIdentifier(textField)] = 120
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeChanged(_:))
        sizeSlider.controlSize = .small
        fixedWidth[ObjectIdentifier(sizeSlider)] = 110
        sizeSlider.toolTip = "Thumbnail size (Cmd-Plus / Cmd-Minus)"
        // Proper push buttons (they read as buttons, not text).
        let sheet = NSButton(title: "Make PDF", target: self, action: #selector(contactSheet(_:)))   // alpha.51: the mode is "Contact Sheet" (alpha.106)
        sheet.toolTip = "Save the shown (or selected) pictures as a PDF contact sheet"
        let compare = NSButton(title: "Compare", target: self, action: #selector(compare(_:)))
        compare.toolTip = "Show 2 to 4 selected pictures side by side"
        for b in [sheet, compare] {
            b.bezelStyle = .texturedRounded
            b.controlSize = .small
            b.font = NSFont.systemFont(ofSize: 11)
        }
        // Rate: a pull-down (the title stays "Rate"); keys 0-5 do the same in the thumbnails.
        rateMenu.addItem(withTitle: "Rate")
        let rateTitles = ["No rating", "\u{2605}", "\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}\u{2605}\u{2605}"]
        for (i, t) in rateTitles.enumerated() {
            rateMenu.addItem(withTitle: "\(t)   (Ctrl-\(i))")
            rateMenu.lastItem?.tag = i
            rateMenu.lastItem?.target = self
            rateMenu.lastItem?.action = #selector(rate(_:))
        }
        rateMenu.menu?.addItem(NSMenuItem.separator())
        rateMenu.addItem(withTitle: "No colour class   (Cmd-0)")
        rateMenu.lastItem?.tag = 100
        rateMenu.lastItem?.target = self
        rateMenu.lastItem?.action = #selector(colorClass(_:))
        for i in 1...8 {
            rateMenu.addItem(withTitle: "\(i)  \(Prefs.colorClassNames[i - 1])   (Cmd-\(i))")
            rateMenu.lastItem?.tag = 100 + i
            rateMenu.lastItem?.target = self
            rateMenu.lastItem?.action = #selector(colorClass(_:))
            if let c = Prefs.colorClassColor(i) { rateMenu.lastItem?.image = PhotoBar.swatch(c) }
        }
        rateMenu.toolTip = "Star rating (Ctrl-0 to 5, or 0 to 5) and Photo Mechanic colour class (Cmd-0 to 8) for the selected pictures"
        // 0.18.15: the two metadata windows (no "..." in button names).
        let meta = NSButton(title: "Edit Metadata", target: self, action: #selector(editMetadata(_:)))
        meta.toolTip = "The selected pictures' own caption, keywords and other IPTC fields, to edit (key: I)"
        let template = NSButton(title: "Metadata Template", target: self, action: #selector(metadataTemplate(_:)))
        template.toolTip = "Your template, kept from last time: write its ticked fields to the selected pictures (Cmd-I)"
        for b in [rateMenu, meta, template] as [NSButton] {
            b.bezelStyle = .texturedRounded
            b.controlSize = .small
            b.font = NSFont.systemFont(ofSize: 11)
        }
        buttons = [sheet, compare, meta, template]
        subfoldersButton.target = self
        subfoldersButton.action = #selector(subfoldersClicked(_:))
        subfoldersButton.controlSize = .small
        subfoldersButton.font = NSFont.systemFont(ofSize: 11)
        subfoldersButton.toolTip = "Show the pictures of all folders inside this one too, in one grid (each caption names its folder)"
        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked(_:))
        rescanButton.controlSize = .small
        rescanButton.font = NSFont.systemFont(ofSize: 11)
        rescanButton.state = Prefs.autoRescan ? .on : .off
        rescanButton.toolTip = "On: coming back to a tab (or opening a folder in the combo window's tree) reads it again. Off (less network traffic): what was shown is shown again - read again only if macOS or the file server reported a change while the tab was away. Cmd-R always reads the folder again."
        rescanObserver = NotificationCenter.default.addObserver(forName: .photoLabAutoRescanChanged, object: nil, queue: .main) { [weak self] _ in
            self?.rescanButton.state = Prefs.autoRescan ? .on : .off
        }
        sortMenu.bezelStyle = .texturedRounded
        sortMenu.controlSize = .small
        sortMenu.font = NSFont.systemFont(ofSize: 11)
        sortMenu.toolTip = "Sort the pictures (the Contact Sheet has its own order; the list view keeps its own)"
        refreshSortMenu()
        elvisKindPopup.addItems(withTitles: ElvisFilter.kinds.map { $0.title })
        elvisKindPopup.target = self
        elvisKindPopup.action = #selector(elvisFilterChanged(_:))
        elvisKindPopup.toolTip = "Only this kind of asset (Elvis is asked again)"
        elvisNoVault.target = self
        elvisNoVault.action = #selector(elvisFilterChanged(_:))
        elvisClear.target = self
        elvisClear.action = #selector(elvisClearClicked(_:))
        elvisClear.toolTip = "Back to all assets, any stars - and out of a search, back to its folder"
        elvisClear.bezelStyle = .texturedRounded
        for c in [elvisKindPopup, elvisNoVault, elvisClear] as [NSControl] {
            c.controlSize = .small
            c.font = NSFont.systemFont(ofSize: 11)
        }
        elvisForLabel.font = NSFont.systemFont(ofSize: 11)
        elvisStars.onChange = { [weak self] in self?.elvisFilterChanged(nil) }
        fixedWidth[ObjectIdentifier(elvisStars)] = elvisStars.frame.width
        filterViews = [elvisForLabel, elvisKindPopup, elvisStars, elvisNoVault, elvisClear, sortMenu, subfoldersButton, rescanButton, formatPopup, stars, dots, textField, rateMenu, template, meta, sheet, compare]
        status.lineBreakMode = .byTruncatingTail
        items = [sizeSlider] + filterViews + [status]
        for v in items {
            v.translatesAutoresizingMaskIntoConstraints = true
            addSubview(v)
        }
    }

    override func layout() {
        super.layout()
        flow()
    }

    /// Lay the items out in rows of the bar's width; ask the pane for the height that takes.
    private func flow() {
        let margin: CGFloat = 10, gap: CGFloat = 8, rowH: CGFloat = 26, pad: CGFloat = 3
        let maxX = max(bounds.width - margin, 200)
        var rows: [[(NSView, CGSize)]] = [[]]
        var x = margin
        for v in items where !v.isHidden {
            var sz = v.intrinsicContentSize
            if let w = fixedWidth[ObjectIdentifier(v)] { sz.width = w }
            if sz.width < 0 { sz.width = v.fittingSize.width > 0 ? v.fittingSize.width : 80 }
            if sz.height < 0 || sz.height > rowH { sz.height = min(max(v.fittingSize.height, 18), rowH - 4) }
            if v === status {
                // The status line takes what is left of the row, or a row of its own if that is too little.
                if maxX - x < 140 && x > margin { rows.append([]); x = margin }
                sz.width = maxX - x
            } else if x > margin && x + sz.width > maxX {
                rows.append([])
                x = margin
            }
            rows[rows.count - 1].append((v, sz))
            x += sz.width + gap
        }
        if rows.count > 1 && rows[rows.count - 1].isEmpty { rows.removeLast() }
        let height = CGFloat(rows.count) * rowH + 2 * pad
        for (r, row) in rows.enumerated() {
            let top = bounds.height - pad - CGFloat(r + 1) * rowH        // not flipped: y counts from the bottom
            var cx = margin
            for (v, sz) in row {
                v.frame = NSRect(x: cx, y: top + (rowH - sz.height) / 2, width: sz.width, height: sz.height)
                cx += sz.width + gap
            }
        }
        if abs(height - neededHeight) > 0.5 {
            neededHeight = height
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                s.onHeightNeeded?(s.neededHeight)
            }
        }
    }

    /// Photography mode shows the filters and tools; the plain thumbnail view only the size slider.
    func setPhotoMode(_ on: Bool) {
        photoOn = on
        applyVisibility()
    }

    /// alpha.143 (user): an Elvis sheet shows only what works there - size, Elvis's order, Subfolders. The rest
    /// (rating, colour classes, camera filter, file types, metadata buttons, PDF, Compare, Auto rescan) work on
    /// files on the drive; they come back one by one as they work with Elvis.
    func setElvisMode(_ on: Bool) {
        if on == elvisMode { return }
        elvisMode = on
        applyVisibility()
    }

    private var photoOn = true
    private(set) var elvisMode = false

    private func applyVisibility() {
        for v in filterViews {
            let inElvis = v === sortMenu || v === subfoldersButton
            let elvisOnly = elvisViews.contains { $0 === v }
            v.isHidden = !photoOn || (elvisMode && !inElvis && !elvisOnly) || (!elvisMode && elvisOnly)
        }
        needsLayout = true
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        fillColor = tm.sidebar
        bottomLine = tm.separator
        status.font = tm.smallFont
        status.textColor = tm.secondaryText
        stars.needsDisplay = true
        dots.needsDisplay = true
    }

    var filter: PhotoFilter {
        var f = PhotoFilter()
        let i = formatPopup.indexOfSelectedItem
        if i > 0 && i - 1 < formatExts.count { f.extensions = [formatExts[i - 1]] }
        f.minRating = stars.value
        f.exactRating = stars.exact
        f.colorClasses = dots.picked
        let names = Prefs.colorClassNames
        for c in 1...8 where c - 1 < names.count { f.classNames[c] = names[c - 1] }
        f.text = textField.stringValue
        return f
    }

    /// The Formats menu lists only the picture types in the folder (with how many). A type that is
    /// picked stays picked while it is there; when it is gone the menu goes back to All types.
    func updateFormats(_ names: [String]) {
        let present = PhotoFilter.formatsPresent(names)
        let exts = present.map { $0.ext }
        let picked = formatPopup.indexOfSelectedItem > 0 && formatPopup.indexOfSelectedItem - 1 < formatExts.count ? formatExts[formatPopup.indexOfSelectedItem - 1] : nil
        let titles = present.map { "\($0.ext.uppercased())  (\($0.count))" }
        let current = (1..<max(1, formatPopup.numberOfItems)).map { formatPopup.item(at: $0)?.title ?? "" }
        if exts == formatExts && titles == current { return }
        formatExts = exts
        formatPopup.removeAllItems()
        formatPopup.addItems(withTitles: ["All types"] + titles)
        if let p = picked, let k = exts.index(of: p) {
            formatPopup.selectItem(at: k + 1)
        } else {
            formatPopup.selectItem(at: 0)
            // The picked type is gone: show all again (after this refresh).
            if picked != nil { DispatchQueue.main.async { [weak self] in self?.filterChanged(nil) } }
        }
    }

    /// The Sort pull-down: its title says the order; ticks on the key and the direction.
    func refreshSortMenu() {
        if let es = elvisSort {
            ElvisSortMenu.fill(sortMenu, current: es, relevance: false, target: self, pick: #selector(elvisSortPicked(_:)))
            needsLayout = true
            return
        }
        let key = sortKey, desc = sortDescending
        sortMenu.removeAllItems()
        sortMenu.addItem(withTitle: "Sort: \(key.title) \(desc ? "\u{2193}" : "\u{2191}")")
        for k in PhotoSortKey.all {
            sortMenu.addItem(withTitle: k.title)
            sortMenu.lastItem?.representedObject = k.rawValue
            sortMenu.lastItem?.state = k == key ? .on : .off
            sortMenu.lastItem?.target = self
            sortMenu.lastItem?.action = #selector(sortKeyPicked(_:))
        }
        sortMenu.menu?.addItem(NSMenuItem.separator())
        for (t, d) in [("Ascending", false), ("Descending", true)] {
            sortMenu.addItem(withTitle: t)
            sortMenu.lastItem?.tag = d ? 1 : 0
            sortMenu.lastItem?.state = d == desc ? .on : .off
            sortMenu.lastItem?.target = self
            sortMenu.lastItem?.action = #selector(sortDirectionPicked(_:))
        }
        sortMenu.sizeToFit()
        needsLayout = true
    }

    @objc private func elvisSortPicked(_ sender: NSMenuItem) {
        guard let cur = elvisSort, let v = ElvisSortMenu.picked(sender, current: cur) else { return }
        elvisSort = v
        refreshSortMenu()
        App.log.info("Elvis Contact Sheet sort: \(v)")
        onElvisSort?(v)
    }

    @objc private func sortKeyPicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let k = PhotoSortKey(rawValue: raw) else { return }
        sortKey = k
        App.log.info("Contact Sheet sort: \(k.rawValue)")
        sortChanged()
    }

    @objc private func sortDirectionPicked(_ sender: NSMenuItem) {
        sortDescending = sender.tag == 1
        sortChanged()
    }

    /// alpha.102: the folder shown (for Remember Last Sorting Method).
    var folder = ""

    /// Remember Last Sorting Method: this folder's last order in Thumbnails, else by file name.
    func applyFolderSort(_ f: String) {
        folder = f
        guard Prefs.rememberSort else { return }
        var k = PhotoSortKey.filename, desc = false
        if let (raw, dsc) = Prefs.folderSort(f, thumbnails: true), let kk = PhotoSortKey(rawValue: raw) { k = kk; desc = dsc }
        if k == sortKey && desc == sortDescending { return }
        sortKey = k
        sortDescending = desc
        refreshSortMenu()
    }

    private func sortChanged() {
        if Prefs.rememberSort && !folder.isEmpty { Prefs.setFolderSort(folder, thumbnails: true, sortKey.rawValue, sortDescending) }
        refreshSortMenu()
        onSortChanged?()
        // alpha.73: the order is this pane's own (other panes keep theirs).
    }

    static let sortChangedNote = Notification.Name("PhotoLabPhotoSortChanged")

    @objc func filterChanged(_ sender: Any?) {
        onFilterChanged?(filter)
    }

    // Informal NSObject method in the 10.13 SDK (needs `override`); a protocol method in later SDKs.
    #if swift(>=4.2)
    func controlTextDidChange(_ obj: Notification) {
        onFilterChanged?(filter)
    }
    #else
    override func controlTextDidChange(_ obj: Notification) {
        onFilterChanged?(filter)
    }
    #endif

    @objc func sizeChanged(_ sender: Any?) {
        onSizeChanged?(CGFloat(sizeSlider.doubleValue))
    }

    @objc func contactSheet(_ sender: Any?) { onContactSheet?() }
    @objc private func rate(_ sender: NSMenuItem) { onRate?(sender.tag) }
    @objc private func colorClass(_ sender: NSMenuItem) { onColorClass?(sender.tag - 100) }
    @objc private func subfoldersClicked(_ sender: NSButton) { onSubfolders?(sender.state == .on) }
    @objc private func rescanClicked(_ sender: NSButton) { Prefs.autoRescan = sender.state == .on }

    deinit { if let o = rescanObserver { NotificationCenter.default.removeObserver(o) } }
    func setSubfolders(_ on: Bool) { subfoldersButton.state = on ? .on : .off }

    /// Colour-class names and colours changed in Settings: update the menu.
    func refreshColorClassMenu() {
        dots.needsDisplay = true
        for i in 1...8 {
            guard let item = rateMenu.menu?.items.first(where: { $0.tag == 100 + i }) else { continue }
            item.title = "\(i)  \(Prefs.colorClassNames[i - 1])   (Cmd-\(i))"
            if let c = Prefs.colorClassColor(i) { item.image = PhotoBar.swatch(c) }
        }
    }

    static func swatch(_ c: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: 12, height: 12))
        img.lockFocus()
        c.setFill()
        NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 10, height: 10), xRadius: 2, yRadius: 2).fill()
        img.unlockFocus()
        return img
    }
    @objc private func editMetadata(_ sender: Any?) { onEditMetadata?() }
    @objc private func metadataTemplate(_ sender: Any?) { onMetadataTemplate?() }
    @objc func compare(_ sender: Any?) { onCompare?() }
}


/// Rating filter: five stars. Click a star: pictures with that many stars or more; click it again: off.
/// Option-click: exactly that many.
final class StarFilterView: NSView {
    private(set) var value = 0
    private(set) var exact = false
    var onChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        updateTip()
    }

    required init?(coder decoder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Show a value (no onChange).
    func set(_ v: Int, exact e: Bool) {
        if v == value && e == exact { return }
        value = max(0, min(5, v))
        exact = e
        updateTip()
        needsDisplay = true
    }

    private func updateTip() {
        toolTip = value == 0 ? "Filter by stars: click a star for that many or more; Option-click for exactly that many"
            : "Showing \(value) star\(value == 1 ? "" : "s")\(exact ? " exactly" : " or more") - click the same star again to show all"
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let n = max(1, min(5, Int(p.x / 16) + 1))
        let wantExact = event.modifierFlags.contains(.option)
        if n == value && wantExact == exact {
            value = 0
            exact = false
        } else {
            value = n
            exact = wantExact
        }
        updateTip()
        needsDisplay = true
        onChange?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let tm = ThemeManager.shared
        let font = NSFont.systemFont(ofSize: 13)
        for i in 0..<5 {
            let on = i < value
            let color = on ? tm.accent : tm.secondaryText.withAlphaComponent(0.55)
            let glyph = on ? "\u{2605}" : "\u{2606}"
            NSAttributedString(string: glyph, attributes: [.font: font, .foregroundColor: color]).draw(at: NSPoint(x: CGFloat(i) * 16 + 1, y: 0))
        }
        if value > 0 && value < 5 {
            let mark = exact ? "=" : "+"
            NSAttributedString(string: mark, attributes: [.font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: tm.accent]).draw(at: NSPoint(x: 81, y: 1))
        }
    }
}

/// Colour-class filter: the eight Photo Mechanic colour classes as dots. Click dots to show only
/// pictures with those classes; click again to remove; none picked shows everything.
final class ColorDotsFilterView: NSView {
    private(set) var picked: Set<Int> = []
    var onChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        updateTip()
    }

    required init?(coder decoder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private func updateTip() {
        let names = Prefs.colorClassNames
        func name(_ n: Int) -> String { return n == 0 ? "no colour" : "\(n) \(n - 1 < names.count ? names[n - 1] : "")" }
        let list = ((1...8).map { name($0) } + ["the crossed dot: no colour"]).joined(separator: ", ")
        toolTip = (picked.isEmpty ? "Filter by colour class - click dots to pick (" : "Showing: " + picked.sorted { ($0 == 0 ? 9 : $0) < ($1 == 0 ? 9 : $1) }.map { name($0) }.joined(separator: ", ") + " - click to change (")
            + list + ")"
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let slot = max(0, min(8, Int((p.x - 2) / 15)))
        let n = slot == 8 ? 0 : slot + 1   // alpha.41: the ninth dot is "no colour" (class 0)
        if picked.contains(n) { picked.remove(n) } else { picked.insert(n) }
        updateTip()
        needsDisplay = true
        onChange?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let tm = ThemeManager.shared
        for i in 1...8 {
            let r = NSRect(x: 2 + CGFloat(i - 1) * 15 + 1.5, y: (bounds.height - 11) / 2, width: 11, height: 11)
            let c = Prefs.colorClassColor(i) ?? tm.secondaryText
            let dim = !picked.isEmpty && !picked.contains(i)
            c.withAlphaComponent(dim ? 0.3 : 1).setFill()
            NSBezierPath(ovalIn: r).fill()
            if picked.contains(i) {
                tm.text.setStroke()
                let ring = NSBezierPath(ovalIn: r.insetBy(dx: -1.5, dy: -1.5))
                ring.lineWidth = 1.5
                ring.stroke()
            }
        }
        // alpha.41: "no colour" - an empty dot with an x.
        let r = NSRect(x: 2 + 8 * 15 + 1.5, y: (bounds.height - 11) / 2, width: 11, height: 11)
        let dim = !picked.isEmpty && !picked.contains(0)
        let c = tm.secondaryText.withAlphaComponent(dim ? 0.35 : 1)
        c.setStroke()
        let o = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
        o.lineWidth = 1.2
        o.stroke()
        let x = NSBezierPath()
        let k = r.insetBy(dx: 3.2, dy: 3.2)
        x.move(to: NSPoint(x: k.minX, y: k.minY)); x.line(to: NSPoint(x: k.maxX, y: k.maxY))
        x.move(to: NSPoint(x: k.minX, y: k.maxY)); x.line(to: NSPoint(x: k.maxX, y: k.minY))
        x.lineWidth = 1.2
        x.stroke()
        if picked.contains(0) {
            tm.text.setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: -1.5, dy: -1.5))
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }
}
