// SettingsWindowController.swift
// Settings: General and Appearance (colors, font, size, density, accent; saved themes).

import AppKit

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTabViewDelegate {
    private struct ColorRole {
        let title: String
        let get: (Theme) -> String
        let set: (inout Theme, String) -> Void
    }

    private let roles: [ColorRole] = [
        ColorRole(title: "Background", get: { $0.background }, set: { $0.background = $1 }),
        ColorRole(title: "Sidebar and bars", get: { $0.sidebar }, set: { $0.sidebar = $1 }),
        ColorRole(title: "Alternate rows", get: { $0.alternateRow }, set: { $0.alternateRow = $1 }),
        ColorRole(title: "Text", get: { $0.text }, set: { $0.text = $1 }),
        ColorRole(title: "Secondary text", get: { $0.secondaryText }, set: { $0.secondaryText = $1 }),
        ColorRole(title: "Highlight accent", get: { $0.accent }, set: { $0.accent = $1 }),
        ColorRole(title: "Selected row", get: { $0.selection }, set: { $0.selection = $1 }),
        ColorRole(title: "Separators", get: { $0.separator }, set: { $0.separator = $1 }),
        ColorRole(title: "Warnings", get: { $0.warning }, set: { $0.warning = $1 }),
        ColorRole(title: "Errors", get: { $0.error }, set: { $0.error = $1 }),
    ]

    private var working = ThemeManager.shared.theme
    private var wells: [NSColorWell] = []
    private let themePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fontPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let densityPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sizeSlider = NSSlider(value: 13, minValue: 10, maxValue: 18, target: nil, action: nil)
    private let sizeLabel = NSTextField(labelWithString: "13 pt")
    private let darkCheck = NSButton(checkboxWithTitle: "Dark system controls (scroll bars, menus, text fields)", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete Theme", target: nil, action: nil)

    private let startPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let startPathLabel = NSTextField(labelWithString: "")
    private let hiddenCheck = NSButton(checkboxWithTitle: "Show hidden files", target: nil, action: nil)
    /// alpha.90: Settings > Lockdown, one box per kind of file change (LockdownOp.all order).
    private let lockdownChecks: [NSButton] = LockdownOp.all.map { NSButton(checkboxWithTitle: "No " + $0.title, target: nil, action: nil) }
    private let foldersCheck = NSButton(checkboxWithTitle: "Keep folders on top when sorting by name or kind", target: nil, action: nil)
    private let rememberSortCheck = NSButton(checkboxWithTitle: "Remember Last Sorting Method (each folder opens in the order last chosen in it; otherwise by name)", target: nil, action: nil)
    // alpha.78 (user): folder sizes in lists, by kind of place (counted in the background after the list appears)
    private let sizesCheck = NSButton(checkboxWithTitle: "Calculate sizes for local folders (this Mac's startup disk)", target: nil, action: nil)
    private let sizesMountedCheck = NSButton(checkboxWithTitle: "Calculate folder sizes for locally mounted drives (external disks, card readers)", target: nil, action: nil)
    private let sizesShareCheck = NSButton(checkboxWithTitle: "Calculate folder sizes for network shares (the same setting as in Network)", target: nil, action: nil)
    // alpha.95 (user): the second Dock icon
    private let sheetDockCheck = NSButton(checkboxWithTitle: "Second Dock icon \u{201C}PhotoLab Contact Sheet\u{201D}: folders and files dropped on it open in a Contact Sheet tab (a file: its folder, with the file selected)", target: nil, action: nil)
    private let viewerCheck = NSButton(checkboxWithTitle: "Use PhotoLab instead of Finder: \u{201C}Show in Finder\u{201D} in other apps and opening folders (Dock, Spotlight, other apps) come to PhotoLab", target: nil, action: nil)
    // alpha.78 (user): Global PhotoLab Mode
    private let globalCheck = NSButton(checkboxWithTitle: "Global PhotoLab Mode: PhotoLab draws the Desktop and adds its own dock", target: nil, action: nil)
    private let dockEdgePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let dockHideCheck = NSButton(checkboxWithTitle: "Hide it until the pointer reaches that edge", target: nil, action: nil)
    private let drivesCheck = NSButton(checkboxWithTitle: "Drives and shares on the Desktop", target: nil, action: nil)
    private let iconSizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let labelPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let dockShownCheck = NSButton(checkboxWithTitle: "Show the PhotoLab dock at the", target: nil, action: nil)
    /// alpha.80 (P13): what Cmd-N opens.
    private let cmdNPopup = NSPopUpButton()
    /// alpha.122 (user): which splits may be made, and window docking.
    private let sideBySideCheck = NSButton(checkboxWithTitle: "Allow side-by-side panes (Split Right)", target: nil, action: nil)
    private let stackedCheck = NSButton(checkboxWithTitle: "Allow stacked panes (Split Down)", target: nil, action: nil)
    private let dockingCheck = NSButton(checkboxWithTitle: "Dock a window when it is dragged onto another PhotoLab window", target: nil, action: nil)
    private let qlCheck = NSButton(checkboxWithTitle: "Space on a file opens macOS Quick Look instead of PhotoLab's preview (a folder always opens in the Contact Sheet)", target: nil, action: nil)
    private let pathBottomCheck = NSButton(checkboxWithTitle: "Path bar at the bottom of the window (above the status bar)", target: nil, action: nil)
    private let reopenCheck = NSButton(checkboxWithTitle: "Reopen windows where and how they were when PhotoLab was quit", target: nil, action: nil)
    private let tabs = NSTabView(frame: NSRect(x: 0, y: 0, width: 760, height: 620))
    private let sidebarRows = NSStackView()
    private let recentPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let frequentPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let indexSettings = IndexSettingsController()
    private let storageSettings = StorageSettingsController()
    private let networkSettings = NetworkSettingsController()
    private let updateSettings = UpdateSettingsController()   // alpha.108
    private let elvisSettings = ElvisSettingsController()     // alpha.134
    private let openWithSettings = OpenWithSettingsController()   // alpha.136
    private let keysSettings = KeysSettingsController()
    let advancedSettings = AdvancedSettingsController()
    private var prefsObserver: NSObjectProtocol?
    private var sidebarObserver: NSObjectProtocol?

    private let sections = SectionList()
    // PhotoLab: search and explanations on/off.
    private let help = SettingsHelp()
    private let searchField = NSSearchField()
    private let helpButton = NSButton(title: "?", target: nil, action: nil)
    private var themeObserver: NSObjectProtocol?

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "PhotoLab Settings"
        // 0.17.3: resizable, and every section scrolls when it doesn't fit (nothing is cut off).
        w.minSize = NSSize(width: 720, height: 420)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        let general = NSTabViewItem(identifier: "general")
        general.label = "General"
        general.view = scrollWrap(buildGeneral())
        let appearance = NSTabViewItem(identifier: "appearance")
        appearance.label = "Appearance"
        appearance.view = scrollWrap(buildAppearance())
        let sidebarTab = NSTabViewItem(identifier: "sidebar")
        sidebarTab.label = "Sidebar"
        sidebarTab.view = scrollWrap(buildSidebar())
        tabs.addTabViewItem(general)
        tabs.addTabViewItem(appearance)
        tabs.addTabViewItem(sidebarTab)
        let photoTab = NSTabViewItem(identifier: "photo")
        photoTab.label = "Contact Sheet"
        photoTab.view = scrollWrap(buildPhotography())
        tabs.addTabViewItem(photoTab)
        let openWithTab = NSTabViewItem(identifier: "openwith")
        openWithTab.label = "Open With"
        openWithTab.view = scrollWrap(openWithSettings.view)
        tabs.addTabViewItem(openWithTab)
        let keysTab = NSTabViewItem(identifier: "keys")
        keysTab.label = "Keys"
        keysTab.view = scrollWrap(keysSettings.view)
        tabs.addTabViewItem(keysTab)
        let indexTab = NSTabViewItem(identifier: "index")
        indexTab.label = "Search Index"
        indexTab.view = scrollWrap(indexSettings.view)
        tabs.addTabViewItem(indexTab)
        let storageTab = NSTabViewItem(identifier: "storage")
        storageTab.label = "Storage & Maintenance"
        storageTab.view = scrollWrap(storageSettings.view)
        tabs.addTabViewItem(storageTab)
        let networkTab = NSTabViewItem(identifier: "network")
        networkTab.label = "Network"
        networkTab.view = scrollWrap(networkSettings.view)
        tabs.addTabViewItem(networkTab)
        let lockdownTab = NSTabViewItem(identifier: "lockdown")
        lockdownTab.label = "Lockdown"
        lockdownTab.view = scrollWrap(buildLockdown())
        tabs.addTabViewItem(lockdownTab)
        let updatesTab = NSTabViewItem(identifier: "updates")
        updatesTab.label = "Updates"
        updatesTab.view = scrollWrap(updateSettings.view)
        tabs.addTabViewItem(updatesTab)
        let elvisTab = NSTabViewItem(identifier: "elvis")
        elvisTab.label = "Elvis"
        elvisTab.view = scrollWrap(elvisSettings.view)
        tabs.addTabViewItem(elvisTab)
        let advancedTab = NSTabViewItem(identifier: "advanced")
        advancedTab.label = "Advanced"
        advancedTab.view = scrollWrap(advancedSettings.view)
        tabs.addTabViewItem(advancedTab)
        storageSettings.onRebuildIndexes = { [weak self] in
            guard let s = self else { return }
            s.tabs.selectTabViewItem(withIdentifier: "index")
            s.indexSettings.rebuildAll()
        }
        // 0.17.5: each section is put in its scroll view before it is added (0.17.3/0.17.4 moved the
        // first section, General, after it was already showing, and it stayed empty).
        tabs.delegate = self
        // 0.14: sections listed down the left in the theme's colours (no system tab strip).
        tabs.tabViewType = .noTabsNoBorder
        tabs.drawsBackground = false
        let content = FillView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        content.fillColor = ThemeManager.shared.background
        sections.setTitles(tabs.tabViewItems.map { $0.label })
        sections.onSelect = { [weak self] i in self?.tabs.selectTabViewItem(at: i) }
        for v in [sections, tabs, searchField, helpButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        sections.topInset = 52
        searchField.placeholderString = "Search settings"
        searchField.scrollsSideways()
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchSettings(_:))
        helpButton.bezelStyle = .helpButton
        helpButton.title = ""
        helpButton.setButtonType(.pushOnPushOff)
        helpButton.state = SettingsHelp.shown ? .on : .off
        helpButton.target = self
        helpButton.action = #selector(toggleHelp(_:))
        helpButton.toolTip = "Show or hide the explanations under the settings (they are always in the tooltips)"
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: helpButton.leadingAnchor, constant: -6),
            helpButton.trailingAnchor.constraint(equalTo: sections.trailingAnchor, constant: -8),
            helpButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
        ])
        NSLayoutConstraint.activate([
            sections.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sections.topAnchor.constraint(equalTo: content.topAnchor),
            sections.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sections.widthAnchor.constraint(equalToConstant: 200),
            tabs.leadingAnchor.constraint(equalTo: sections.trailingAnchor, constant: 8),
            tabs.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        w.contentView = content
        themeObserver = NotificationCenter.default.addObserver(forName: .findThemeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.restyle()
        }
        restyle()
        w.center()
        refreshGeneral()
        refreshAppearance()
        prefsObserver = NotificationCenter.default.addObserver(forName: .findPrefsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshGeneral()
        }
        sidebarObserver = NotificationCenter.default.addObserver(forName: .findVolumesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshSidebar()
        }
        refreshSidebar()
        help.install(pages: scrolls.map { $0.page })
    }

    // MARK: PhotoLab search / explanations

    @objc private func toggleHelp(_ sender: NSButton) {
        SettingsHelp.shown = sender.state == .on
        help.apply()
        fitSections(nil)
    }

    @objc private func searchSettings(_ sender: NSSearchField) {
        let q = sender.stringValue.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { sections.matchCounts = nil; return }
        let found = scrolls.map { SettingsHelp.matches(q, on: $0.page) }
        sections.matchCounts = found.map { $0.count }
        let cur = tabs.indexOfTabViewItem(tabs.selectedTabViewItem ?? tabs.tabViewItems[0])
        let pick = (cur < found.count && !found[cur].isEmpty) ? cur : (found.index { !$0.isEmpty } ?? -1)
        guard pick >= 0 else { return }
        if pick != cur { tabs.selectTabViewItem(at: pick); sections.select(pick) }
        DispatchQueue.main.async { [weak self] in
            self?.fitSections(nil)
            if let v = found[pick].first(where: { !SettingsWindowController.hiddenInside($0) }) { SettingsHelp.flash(v) }
        }
    }

    private static func hiddenInside(_ v: NSView) -> Bool {
        var x: NSView? = v
        while let y = x { if y.isHidden { return true }; x = y.superview }
        return false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        if let o = prefsObserver { NotificationCenter.default.removeObserver(o) }
        if let o = sidebarObserver { NotificationCenter.default.removeObserver(o) }
        if let o = themeObserver { NotificationCenter.default.removeObserver(o) }
    }

    /// The window in the current theme (again after rows are rebuilt or the theme changes).
    func restyle() {
        guard let w = window else { return }
        (w.contentView as? FillView)?.fillColor = ThemeManager.shared.background
        sections.needsDisplay = true
        ThemeStyler.style(window: w)
    }

    override func showWindow(_ sender: Any?) {
        working = ThemeManager.shared.theme
        refreshAppearance()
        refreshGeneral()
        refreshLockdown()
        indexSettings.refresh()
        storageSettings.refresh()
        networkSettings.refresh()
        updateSettings.refresh()
        advancedSettings.refresh()
        super.showWindow(sender)
        restyle()
        advancedSettings.setVisible(tabs.selectedTabViewItem?.identifier as? String == "advanced")
        // 0.17.5: a line in the log about each section's size (in case one shows empty again).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let s = self else { return }
            s.fitSections(nil)
            for (i, sc) in s.scrolls.enumerated() {
                let f = sc.page.frame, v = sc.scroll.frame
                App.log.info("Settings section \(i + 1): page \(Int(f.width))x\(Int(f.height)), shown in \(Int(v.width))x\(Int(v.height)), \(sc.page.subviews.count) parts, in window: \(sc.scroll.window != nil ? "yes" : "no")")
            }
        }
    }

    // MARK: Scrolling sections (0.17.3)

    private final class SectionScroll {
        let scroll: NSScrollView
        let page: NSView
        let width: NSLayoutConstraint
        let height: NSLayoutConstraint
        init(scroll: NSScrollView, page: NSView, width: NSLayoutConstraint, height: NSLayoutConstraint) {
            self.scroll = scroll; self.page = page; self.width = width; self.height = height
        }
    }
    private var scrolls: [SectionScroll] = []

    /// A section in a scroll view: as big as the window allows, bigger (scrolling) when its contents need it.
    private func scrollWrap(_ page: NSView) -> NSView {
        let sv = NSScrollView(frame: page.frame)
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = false
        sv.borderType = .noBorder
        let doc = FlippedView(frame: page.frame)
        doc.translatesAutoresizingMaskIntoConstraints = false
        page.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(page)
        sv.documentView = doc
        let w = page.widthAnchor.constraint(equalToConstant: page.frame.width)
        let h = page.heightAnchor.constraint(equalToConstant: page.frame.height)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: doc.topAnchor),
            page.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.topAnchor.constraint(equalTo: sv.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: sv.contentView.leadingAnchor),
            w, h,
        ])
        scrolls.append(SectionScroll(scroll: sv, page: page, width: w, height: h))
        NotificationCenter.default.addObserver(self, selector: #selector(fitSections(_:)), name: NSView.frameDidChangeNotification, object: sv)
        sv.postsFrameChangedNotifications = true
        return sv
    }

    /// Each section's page: at least the visible size, and as large as what is on it.
    @objc private func fitSections(_ sender: Any?) {
        for sc in scrolls {
            let visible = sc.scroll.contentView.bounds.size
            sc.page.layoutSubtreeIfNeeded()
            var needW: CGFloat = 0, needH: CGFloat = 0
            let b = sc.page.bounds
            // Every control on the page (also ones sticking out of their row), in page coordinates.
            var stack: [NSView] = sc.page.subviews
            var seen = 0
            while let v = stack.popLast(), seen < 3000 {
                seen += 1
                if v.isHidden { continue }
                let f = v.convert(v.bounds, to: sc.page)
                needW = max(needW, f.maxX + 24)
                needH = max(needH, (sc.page.isFlipped ? f.maxY : b.maxY - f.minY) + 24)
                if !(v is NSScrollView) && !(v is NSTableView) { stack.append(contentsOf: v.subviews) }
            }
            let w = max(visible.width, needW)
            let h = max(visible.height, needH)
            if abs(sc.width.constant - w) > 0.5 { sc.width.constant = w }
            if abs(sc.height.constant - h) > 0.5 { sc.height.constant = h }
        }
    }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        DispatchQueue.main.async { [weak self] in self?.fitSections(nil) }
        let id = tabViewItem?.identifier as? String ?? ""
        advancedSettings.setVisible(id == "advanced")
        if id == "storage" { storageSettings.refresh() }
        if id == "network" { networkSettings.refresh() }
        if id == "index" { indexSettings.refresh() }
        if id == "keys" { keysSettings.refresh() }
        if id == "elvis" { elvisSettings.refresh() }
        if id == "openwith" { openWithSettings.refresh() }
        if let item = tabViewItem { sections.select(tabView.indexOfTabViewItem(item)) }
        restyle()
        help.apply()   // PhotoLab: a section rebuilt its rows - explanations as the "?" says
    }

    func windowWillClose(_ notification: Notification) {
        advancedSettings.setVisible(false)
        for w in wells + classWells { w.deactivate() }
        NSColorPanel.shared.orderOut(nil)
    }

    // MARK: Photography (0.14): colour class names and colours, as in Photo Mechanic

    private var classFields: [NSTextField] = []
    private let sidecarCheck = NSButton(checkboxWithTitle: "1  XMP sidecar of RAW pictures (.xmp beside the RAW)", target: nil, action: nil)
    private let embXMPCheck = NSButton(checkboxWithTitle: "2  Embedded XMP inside RAW files", target: nil, action: nil)
    private let embIPTCCheck = NSButton(checkboxWithTitle: "3  Embedded IPTC (inside the picture file)", target: nil, action: nil)
    private var modeRadios: [NSButton] = []
    private var etModeRadios: [NSButton] = []
    private let setsCheck = NSButton(checkboxWithTitle: "List view: a RAW, its JPEG and its .xmp sidecar are one row (Ext column \u{201C}NEF+JPG+XMP\u{201D})", target: nil, action: nil)
    private let twinCheck = NSButton(checkboxWithTitle: "Contact Sheet: a RAW, its JPEG and its .xmp sidecar are one picture (the RAW, with a \u{201C}NEF+JPG\u{201D} badge)", target: nil, action: nil)
    private let thumbMemPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let thumbAheadPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let thumbThreadsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private static let memChoices = [128, 256, 512, 1024, 2048]
    private static let aheadChoices = [0, 1, 2, 4]
    private static let threadChoices = [2, 4, 6, 8]
    private let previewDelayPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private static let delayChoices = [0, 50, 100, 150, 250, 400, 600]
    private static let previewMemChoices = [5, 10, 15, 25, 35, 50]
    private let previewMemPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let etCountPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let etIdlePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private static let idleChoices = [1, 2, 5, 10, 15, 30, 60]
    private let inPlaceFastCheck = NSButton(checkboxWithTitle: "Faster check: PhotoLab reads back the bytes it wrote (instead of ExifTool reading every value back)", target: nil, action: nil)
    private let nativeReadCheck = NSButton(checkboxWithTitle: "Read the old values with PhotoLab's own reader (sidecars, JPEG, NEF/NRW/DNG/ARW/PEF/TIFF)", target: nil, action: nil)
    private let nativeSidecarCheck = NSButton(checkboxWithTitle: "Write .xmp sidecars with PhotoLab's own writer", target: nil, action: nil)
    private let nativeDoubleCheck = NSButton(checkboxWithTitle: "Also have ExifTool read back every sidecar PhotoLab wrote itself", target: nil, action: nil)
    private var flushRadios: [NSButton] = []
    private let lanesCheck = NSButton(checkboxWithTitle: "Write big files (100 MB or more) in a lane of their own, so the other files don't wait for them", target: nil, action: nil)
    private let inPlaceCheck = NSButton(checkboxWithTitle: "Faster: change only the metadata part of the file, in place, when possible", target: nil, action: nil)
    private let stepCheck = NSButton(checkboxWithTitle: "Arrow keys step through thumbnails in whole rows, without animation", target: nil, action: nil)
    private var classWells: [NSColorWell] = []
    /// alpha.90: which set of names the eight classes use (ColorClassNames.presets, then "Your own names").
    private let classNamesPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    private func buildPhotography() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 2500))
        let intro = NSTextField(wrappingLabelWithString: "Colour classes are written into Photo Mechanic's own field (in the picture, or in the .xmp sidecar for RAW files), so Photo Mechanic shows them. Set the names to exactly those in Photo Mechanic > Preferences > General (Names menu: the same sets as Photo Mechanic's snapshot button): as Photo Mechanic does with \u{201C}Synchronize Color Class with IPTC/XMP Label\u{201D} on, PhotoLab writes the class's name as the XMP Label, and a picture with only a Label (from Lightroom or Bridge) shows the class with that name. Where a file has Photo Mechanic's combined Prefs field, its class and rating are kept in step. The colours are only how PhotoLab shows the classes.\n\nKeys in the Contact Sheet (pictures selected), as set in Settings > Keys: Cmd-1 to Cmd-8 set a colour class, Cmd-0 removes it; Ctrl-1 to Ctrl-5 (or 1 to 5) set stars, Ctrl-0 (or 0) removes them. With Cmd for colour classes, Cmd-1/2 don't switch views there: use the view buttons.")
        intro.textColor = NSColor.secondaryLabelColor
        var rows: [NSView] = [intro]
        classNamesPopup.addItems(withTitles: ColorClassNames.presets.map { $0.title } + ["Your own names"])
        classNamesPopup.lastItem?.isEnabled = false        // shown, not picked: type a name to get it
        classNamesPopup.autoenablesItems = false
        classNamesPopup.target = self
        classNamesPopup.action = #selector(classNamesPicked(_:))
        rows.append(row([NSTextField(labelWithString: "Names:"), classNamesPopup]))
        let names = Prefs.colorClassNames, colors = Prefs.colorClassColors
        for i in 0..<8 {
            let num = NSTextField(labelWithString: "\(i + 1)")
            num.translatesAutoresizingMaskIntoConstraints = false
            num.widthAnchor.constraint(equalToConstant: 20).isActive = true
            let well = NSColorWell(frame: NSRect(x: 0, y: 0, width: 44, height: 24))
            well.color = ThemeManager.color(colors[i])
            well.target = self
            well.action = #selector(classChanged(_:))
            well.translatesAutoresizingMaskIntoConstraints = false
            well.widthAnchor.constraint(equalToConstant: 44).isActive = true
            well.heightAnchor.constraint(equalToConstant: 24).isActive = true
            let field = NSTextField(string: names[i])
            field.target = self
            field.action = #selector(classChanged(_:))
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 220).isActive = true
            classWells.append(well)
            classFields.append(field)
            rows.append(row([num, well, field]))
        }
        showClassNamesPreset(names)
        let reset = NSButton(title: "Default Names and Colours", target: self, action: #selector(resetClasses(_:)))
        rows.append(reset)
        stepCheck.state = Prefs.photoArrowSteps ? .on : .off
        stepCheck.target = self
        stepCheck.action = #selector(stepChanged(_:))
        rows.append(stepCheck)
        // 0.17: the explanation on its own wrapped line, so nothing runs past the window.
        let stepNote = NSTextField(wrappingLabelWithString: "The mouse and trackpad still scroll smoothly.")
        stepNote.textColor = NSColor.secondaryLabelColor
        stepNote.font = NSFont.systemFont(ofSize: 11)
        stepNote.translatesAutoresizingMaskIntoConstraints = false
        stepNote.widthAnchor.constraint(equalToConstant: 600).isActive = true
        rows.append(stepNote)

        // 0.18.5: how metadata is written - RAW files, and how rewritten files are checked.
        func note(_ s: String, indent: Bool = true) -> NSView {
            let l = NSTextField(wrappingLabelWithString: s)
            l.textColor = NSColor.secondaryLabelColor
            l.font = NSFont.systemFont(ofSize: 11)
            l.translatesAutoresizingMaskIntoConstraints = false
            l.widthAnchor.constraint(equalToConstant: indent ? 580 : 620).isActive = true
            if !indent { return l }
            let pad = NSView()
            pad.translatesAutoresizingMaskIntoConstraints = false
            pad.widthAnchor.constraint(equalToConstant: 20).isActive = true
            return row([pad, l])
        }
        // 0.18.10: RAW + JPEG pairs. PhotoLab: one heading for both kinds of sets (list rows, photo pictures).
        let setHead = NSTextField(labelWithString: "Sets: files with the same name (DSC_1.NEF, DSC_1.JPG, DSC_1.xmp)")
        setHead.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        rows.append(setHead)
        setsCheck.state = FileSets.enabled ? .on : .off
        setsCheck.target = self
        setsCheck.action = #selector(setsChanged(_:))
        rows.append(setsCheck)
        twinCheck.state = Prefs.hideJPEGTwins ? .on : .off
        twinCheck.target = self
        twinCheck.action = #selector(twinChanged(_:))
        rows.append(twinCheck)
        // alpha.131 (user and Justin): one rule for both views, each view switched on or off on its own.
        rows.append(note("One rule for both views: a RAW (NEF, CR3 ...) with its JPG / HEIC and its .xmp of the same name in the same folder is one picture. With no other RAW there, a DNG is the RAW of its group; beside a NEF of the same name it stands alone. JPG + XMP without a RAW are not a group."))
        rows.append(note("Box on: copy, move, drag, Trash, Delete, rename, Batch Rename (one number per picture), Find and Replace, stars, labels and every metadata change go to the whole picture. Box off: exactly the files you pick (a RAW's metadata still goes to its .xmp, where it lives; its JPG is separate)."))

        // PhotoLab P18: which Edit Metadata window I opens.
        let meCheck = NSButton(checkboxWithTitle: "Edit Metadata (I): PhotoLab's editor - follows the selection, with the picture, carry fields and the smart field", target: self, action: #selector(metaEditorChanged(_:)))
        meCheck.state = Prefs.photoLabMetaEditor ? .on : .off
        rows.append(meCheck)
        rows.append(note("Off: Find's editor (a form for the selected pictures, closed after Apply). The Metadata Template (Cmd-I) is the same either way."))

        // PhotoLab P17: what the contact sheet shows under each picture (PhotoLab 1's "extra rows").
        let rowsHead = NSTextField(labelWithString: "Rows under each picture (Contact Sheet, up to 4)")
        rowsHead.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        rows.append(rowsHead)
        var rowBoxes: [NSView] = []
        for (id, title) in ThumbnailGrid.rowChoices {
            let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(sheetRowChanged(_:)))
            b.identifier = NSUserInterfaceItemIdentifier("sheetRow." + id)
            b.state = ThumbnailGrid.sheetRows.contains(id) ? .on : .off
            rowBoxes.append(b)
        }
        let rowGrid1 = NSStackView(views: Array(rowBoxes.prefix(4))); rowGrid1.orientation = .horizontal; rowGrid1.spacing = 16
        let rowGrid2 = NSStackView(views: Array(rowBoxes.dropFirst(4))); rowGrid2.orientation = .horizontal; rowGrid2.spacing = 16
        rows.append(rowGrid1)
        rows.append(rowGrid2)
        rows.append(note("The name, these rows, then the stars on the colour class's colour. Click a star to rate a picture (the same star again removes the rating)."))

        // 0.18.10: thumbnails - memory, preparing ahead, decoding.
        let thHead = NSTextField(labelWithString: "Thumbnails and scrolling (Contact Sheet)")
        thHead.font = NSFont.boldSystemFont(ofSize: 13)
        rows.append(thHead)
        rows.append(note("Each thumbnail is drawn once and kept ready in memory, so scrolling only copies finished pictures. More memory = more of a big folder stays ready (fewer redraws when you scroll back); preparing ahead = smoother fast scrolling, more work right after opening a folder.", indent: false))
        thumbMemPopup.addItems(withTitles: SettingsWindowController.memChoices.map { $0 >= 1024 ? "\($0 / 1024) GB" : "\($0) MB" })
        thumbMemPopup.selectItem(at: SettingsWindowController.memChoices.index(of: Prefs.thumbMemoryMB) ?? 2)
        thumbAheadPopup.addItems(withTitles: SettingsWindowController.aheadChoices.map { $0 == 0 ? "Only what is in view" : "\($0) screen\($0 == 1 ? "" : "s") above and below" })
        thumbAheadPopup.selectItem(at: SettingsWindowController.aheadChoices.index(of: Prefs.thumbPrepareScreens) ?? 2)
        thumbThreadsPopup.addItems(withTitles: SettingsWindowController.threadChoices.map { "\($0)" })
        thumbThreadsPopup.selectItem(at: SettingsWindowController.threadChoices.index(of: Prefs.thumbThreads) ?? 1)
        previewDelayPopup.addItems(withTitles: SettingsWindowController.delayChoices.map { $0 == 0 ? "none" : "\($0) ms" })
        previewDelayPopup.selectItem(at: SettingsWindowController.delayChoices.index(of: FastPreview.previewDelayMs) ?? 3)
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / Double(1 << 30)
        previewMemPopup.addItems(withTitles: SettingsWindowController.previewMemChoices.map {
            String(format: "%d%% of RAM (%.1f GB)", $0, ramGB * Double($0) / 100)
        })
        previewMemPopup.selectItem(at: SettingsWindowController.previewMemChoices.firstIndex(of: FastPreview.memoryPercent) ?? 3)
        for pop in [thumbMemPopup, thumbAheadPopup, thumbThreadsPopup, previewDelayPopup, previewMemPopup] {
            pop.target = self
            pop.action = #selector(thumbChanged(_:))
        }
        rows.append(row([NSTextField(labelWithString: "Memory for ready thumbnails:"), thumbMemPopup,
                         NSTextField(labelWithString: "(512 MB holds about 2,000 at the middle size)")]))
        rows.append(row([NSTextField(labelWithString: "Prepare thumbnails ahead:"), thumbAheadPopup]))
        rows.append(row([NSTextField(labelWithString: "Pictures read at the same time:"), thumbThreadsPopup,
                         NSTextField(labelWithString: "(more = faster to fill, busier disk/network; from the next folder)")]))
        rows.append(row([NSTextField(labelWithString: "Preview delay (Space window):"), previewDelayPopup,
                         NSTextField(labelWithString: "(the preview reads only after the selection rests this long)")]))
        rows.append(row([NSTextField(labelWithString: "Memory for screen-size previews:"), previewMemPopup,
                         NSTextField(labelWithString: "(about 15 MB each on a big screen; with 2 GB or more, 8 are read ahead)")]))

        let head = NSTextField(labelWithString: "Writing metadata (stars, colour classes, Edit Metadata, Find and Replace)")
        head.font = NSFont.boldSystemFont(ofSize: 13)
        rows.append(head)
        rows.append(note("Where the values are written - all three by default, each with the same complete set. Writing inside a picture (2 or 3) always rewrites the whole file; a sidecar is a few KB, so writing only sidecars is the FASTEST for RAW pictures, even thousands on a slow share.", indent: false))
        for (b, on) in [(sidecarCheck, Prefs.metaSidecar), (embXMPCheck, Prefs.metaEmbeddedXMP), (embIPTCCheck, Prefs.metaEmbeddedIPTC)] {
            b.state = on ? .on : .off
            b.target = self
            b.action = #selector(placesChanged(_:))
        }
        rows.append(sidecarCheck)
        rows.append(note("On: a RAW without a sidecar gets one. Off: no new sidecars - but a sidecar that already exists is always kept up to date (Photo Mechanic reads it first, so an old one would show old values)."))
        rows.append(embXMPCheck)
        rows.append(note("The XMP inside the RAW file itself. JPEG, TIFF, PNG always get their XMP inside - it is their only XMP. Stars and colour classes exist only in XMP, so 1 or 2 always stays on."))
        rows.append(embIPTCCheck)
        rows.append(note("IPTC inside every picture that can hold it (JPEG, TIFF; RAW where its type has IPTC) - the older standard many newsroom and agency systems still read: caption, headline, keywords, credit..."))
        rows.append(note("With 2 or 3 on, RAW files are rewritten too (checked, then the previous version is removed - PhotoLab keeps no copy in the Trash); with only 1 on, RAW files are never touched.", indent: false))
        let modes: [(MetaWriteMode, String, String)] = [
            (.workingCopy, "Safest, slowest: separate working copy + picture fingerprint",
             "Each file is first copied, the copy is changed, and its picture data is compared with the original's. About 4 reads + 2 writes of every file. No safer than the next one; for comparison or a share that misbehaves."),
            (.fingerprint, "Safe: picture fingerprint, no extra copy",
             "ExifTool writes the new version straight beside the original; PhotoLab checks every value AND that the picture data is identical before it takes the original's place. About 3 reads + 1 write of every file."),
            (.fingerprintLocal, "Fingerprint on this Mac's disks; fast on network shares",
             "Full check on your own disks; on shares the fastest way below. About 1 read + 1 write on shares."),
            (.fast, "Fastest (default in PhotoLab): no picture fingerprint",
             "Every value is still read back and checked, and the original stays untouched until then; only the proof that the picture data is identical is skipped. 1 read + 1 write of every file."),
        ]
        inPlaceCheck.state = Prefs.metaInPlace ? .on : .off
        inPlaceCheck.target = self
        inPlaceCheck.action = #selector(inPlaceChanged(_:))
        rows.append(inPlaceCheck)
        rows.append(note("FASTEST (on by default in PhotoLab). NEF, NRW, DNG, ARW, PEF and TIFF: only the new XMP / IPTC block (a few KB) and the small directory entry pointing to it are written - the rest of the file, the picture included, is never written. JPEG: only when the new values fit into the space the old ones take (often after a first normal write); otherwise the normal way below. Before each change PhotoLab notes the bytes it will overwrite; it reads every value back, and puts the old bytes back if anything isn't as asked or PhotoLab stops half way (at the next start). The file isn't copied first; Undo puts the old values back."))
        inPlaceFastCheck.state = Prefs.inPlaceExifToolCheck ? .off : .on
        inPlaceFastCheck.target = self
        inPlaceFastCheck.action = #selector(inPlaceFastChanged(_:))
        rows.append(inPlaceFastCheck)
        rows.append(note("Off (SAFEST): after each in-place change ExifTool reads every value back - an independent check. On (default in PhotoLab, FASTEST): PhotoLab reads back exactly the bytes it wrote, checks that the file's structure is sound, and (0.18.11) reads every value back with its own reader; only the second program's opinion is skipped."))
        rows.append(NSTextField(labelWithString: "Files that are rewritten (2 and 3 above, when not changed in place), how carefully:"))
        for (m, title, desc) in modes {
            let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(modeChanged(_:)))
            b.tag = m.rawValue
            b.state = Prefs.metaWriteMode == m ? .on : .off
            modeRadios.append(b)
            rows.append(b)
            rows.append(note(desc))
        }
        rows.append(note("In every mode the original stays as it was until the new version has been written and checked; Undo puts the old values back.", indent: false))
        // alpha.126 (user): two lanes for metadata writes.
        lanesCheck.state = Prefs.metaLanes ? .on : .off
        lanesCheck.target = self
        lanesCheck.action = #selector(lanesChanged(_:))
        rows.append(lanesCheck)
        rows.append(note("On (default): pictures of 100 MB or more (big PSDs, PSBs, TIFFs) are written one at a time by a writer of their own, and the other files keep going beside them - a few slow files no longer hold up a thousand quick ones. Each writer helps the other when it runs out of its own files. Off: every file in folder order, three writers side by side, as before. Nothing about how each file is written and checked changes."))

        // 0.18.11: Find's own reader and writer (no ExifTool in the common case).
        let nHead = NSTextField(labelWithString: "Speed: PhotoLab's own reader and writer")
        nHead.font = NSFont.boldSystemFont(ofSize: 13)
        rows.append(nHead)
        rows.append(note("Asking ExifTool costs time per file, even when it is kept running. PhotoLab can do the common jobs itself. Each box is its own choice; anything PhotoLab's reader or writer isn't sure of (an unusual file, a property written in two ways) goes to ExifTool automatically.", indent: false))
        let nativeBoxes: [(NSButton, Bool, String)] = [
            (nativeReadCheck, Prefs.metaNativeRead, "On (default, FASTER): before a change PhotoLab reads the current values itself (needed for Undo, and so a RAW and its sidecar get the same full set). Off (SLOWER): ExifTool reads every file first. Equally safe: these values are only read."),
            (nativeSidecarCheck, Prefs.metaNativeSidecar, "On (default, FASTER): PhotoLab writes the sidecar's new version itself, beside the old one: only the fields you changed are changed, everything else in it (Camera Raw / Capture One settings, Photo Mechanic's own fields) is kept exactly. PhotoLab then reads it back byte for byte and value for value before it takes the old one's place. Off: ExifTool writes every sidecar (slower, an independent program's work)."),
            (nativeDoubleCheck, Prefs.metaNativeDoubleCheck, "Off (default, FASTER): PhotoLab's own reading-back is the check. On (SAFEST, slower): ExifTool also reads back every sidecar PhotoLab wrote, as a second opinion, before it takes the old one's place."),
        ]
        for (box, on, desc) in nativeBoxes {
            box.state = on ? .on : .off
            box.target = self
            box.action = #selector(nativeChanged(_:))
            rows.append(box)
            rows.append(note(desc))
        }
        // 0.18.14: how each change is put on the disk - three choices.
        let fHead = NSTextField(labelWithString: "After each changed file")
        fHead.font = NSFont.boldSystemFont(ofSize: 12)
        rows.append(fHead)
        let flushes: [(FlushMode, String, String)] = [
            (.full, "Thorough flush (SAFEST)", "PhotoLab waits until the drive confirms each change is on the disk itself, past its own cache: safe even against a power cut a moment later. The slowest: on a local SSD about 15 ms per RAW."),
            (.normal, "Normal flush (FASTER)", "PhotoLab waits until each change is handed to the drive. A power cut in the second after a change could still lose it, or leave that file's new metadata half-written."),
            (.none, "No flush (default in PhotoLab, FASTEST, as ExifTool and most apps do)", "PhotoLab goes straight on; macOS writes the changes within seconds. Safe if PhotoLab or another app stops or crashes. A power cut or macOS crash in those seconds can leave the metadata of the files changed last half-written - in the worst case such a RAW won't open until repaired (PhotoLab puts the old bytes back at its next start if its note reached the disk). The picture data itself is never written by a metadata change."),
        ]
        for (m, title, desc) in flushes {
            let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(flushChanged(_:)))
            b.tag = m.rawValue
            b.state = Prefs.metaFlush == m ? .on : .off
            flushRadios.append(b)
            rows.append(b)
            rows.append(note(desc))
        }
        rows.append(note("On a network share the server decides when the data reaches its disks, whatever is chosen here.", indent: false))

        // 0.18.9: ExifTool Behavior.
        let etHead = NSTextField(labelWithString: "ExifTool Behavior")
        etHead.font = NSFont.boldSystemFont(ofSize: 13)
        rows.append(etHead)
        rows.append(note("PhotoLab keeps ExifTool running and sends it one job after another, so it doesn't start anew (about a second on this iMac) for each job. When should it run?", indent: false))
        let etModes: [(Int, String, String)] = [
            (0, "Ready at all times: started with PhotoLab, kept until PhotoLab quits",
             "The first rating or caption of the day is as quick as the rest. Uses a little memory (about 20-30 MB per ExifTool) all day."),
            (1, "With the Contact Sheet (recommended): started when a pane shows a Contact Sheet",
             "Kept while any pane shows thumbnails or a Contact Sheet (for as long as that pane is open); stopped when the last one leaves it or closes."),
            (2, "Only when needed: started by the first metadata job",
             "The first job waits for ExifTool to start; stopped after the idle time below."),
        ]
        for (tag, title, desc) in etModes {
            let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(etModeChanged(_:)))
            b.tag = tag
            b.state = Prefs.exifToolMode == tag ? .on : .off
            etModeRadios.append(b)
            rows.append(b)
            rows.append(note(desc))
        }
        etCountPopup.addItems(withTitles: ["1", "2", "3", "4"])
        etCountPopup.selectItem(at: Prefs.exifToolCount - 1)
        etCountPopup.target = self
        etCountPopup.action = #selector(etCountChanged(_:))
        rows.append(row([NSTextField(labelWithString: "ExifTools working side by side:"), etCountPopup,
                         NSTextField(labelWithString: "(4 = fastest on this iMac's 4 cores; applies after PhotoLab restarts)")]))
        etIdlePopup.addItems(withTitles: SettingsWindowController.idleChoices.map { "\($0) min" })
        etIdlePopup.selectItem(at: SettingsWindowController.idleChoices.index(of: Prefs.exifToolIdleMinutes) ?? 2)
        etIdlePopup.target = self
        etIdlePopup.action = #selector(etIdleChanged(_:))
        rows.append(row([NSTextField(labelWithString: "Stop after no work for:"), etIdlePopup,
                         NSTextField(labelWithString: "(when nothing above keeps it running)")]))
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        v.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
            intro.widthAnchor.constraint(equalToConstant: 620),
        ])
        return v
    }

    @objc private func classChanged(_ sender: Any?) {
        Prefs.colorClassNames = classFields.map { $0.stringValue.trimmingCharacters(in: .whitespaces) }
        Prefs.colorClassColors = classWells.map { ThemeManager.hex(of: $0.color) }
        showClassNamesPreset(Prefs.colorClassNames)
    }

    /// alpha.90: a set of names picked from the menu fills the eight fields (each can still be changed).
    @objc private func classNamesPicked(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        guard i >= 0 && i < ColorClassNames.presets.count else { return }
        let names = ColorClassNames.presets[i].names
        for (k, f) in classFields.enumerated() where k < names.count { f.stringValue = names[k] }
        Prefs.colorClassNames = names
        App.log.info("Colour class names: \(ColorClassNames.presets[i].title)")
    }

    private func showClassNamesPreset(_ names: [String]) {
        classNamesPopup.selectItem(at: ColorClassNames.preset(of: names) ?? ColorClassNames.presets.count)
    }

    @objc private func placesChanged(_ sender: NSButton) {
        // Stars and colour classes need XMP somewhere: the sidecar or embedded XMP stays on.
        if sidecarCheck.state == .off && embXMPCheck.state == .off {
            (sender === sidecarCheck ? embXMPCheck : sidecarCheck).state = .on
        }
        Prefs.metaSidecar = sidecarCheck.state == .on
        Prefs.metaEmbeddedXMP = embXMPCheck.state == .on
        Prefs.metaEmbeddedIPTC = embIPTCCheck.state == .on
        App.log.info("Metadata places: sidecar \(Prefs.metaSidecar ? "ON" : "OFF"), embedded XMP \(Prefs.metaEmbeddedXMP ? "ON" : "OFF"), embedded IPTC \(Prefs.metaEmbeddedIPTC ? "ON" : "OFF")")
    }

    @objc private func etModeChanged(_ sender: NSButton) {
        Prefs.exifToolMode = sender.tag
        for b in etModeRadios { b.state = b.tag == sender.tag ? .on : .off }
        ExifToolKeeper.apply()
    }

    @objc private func etCountChanged(_ sender: NSPopUpButton) {
        Prefs.exifToolCount = sender.indexOfSelectedItem + 1
        App.log.info("ExifTool: \(Prefs.exifToolCount) side by side from the next start of PhotoLab")
    }

    @objc private func etIdleChanged(_ sender: NSPopUpButton) {
        let i = max(0, sender.indexOfSelectedItem)
        Prefs.exifToolIdleMinutes = SettingsWindowController.idleChoices[min(i, SettingsWindowController.idleChoices.count - 1)]
        ExifToolKeeper.apply()
    }

    @objc private func nativeChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if sender === nativeReadCheck { Prefs.metaNativeRead = on }
        if sender === nativeSidecarCheck { Prefs.metaNativeSidecar = on }
        if sender === nativeDoubleCheck { Prefs.metaNativeDoubleCheck = on }
        App.log.info("Metadata: PhotoLab's own reader \(Prefs.metaNativeRead ? "ON" : "OFF"), own sidecar writer \(Prefs.metaNativeSidecar ? "ON" : "OFF"), ExifTool double check \(Prefs.metaNativeDoubleCheck ? "ON" : "OFF")")
    }

    @objc private func flushChanged(_ sender: NSButton) {
        guard let m = FlushMode(rawValue: sender.tag) else { return }
        for b in flushRadios { b.state = b === sender ? .on : .off }
        Prefs.metaFlush = m
        App.log.info("Metadata: after each changed file - " + ["thorough flush", "normal flush", "no flush"][m.rawValue])
    }

    @objc private func inPlaceFastChanged(_ sender: NSButton) {
        Prefs.inPlaceExifToolCheck = sender.state == .off
        App.log.info("Metadata in place: check by \(Prefs.inPlaceExifToolCheck ? "ExifTool" : "PhotoLab (bytes)")")
    }

    @objc private func lanesChanged(_ sender: NSButton) {
        Prefs.metaLanes = sender.state == .on
        App.log.info("Metadata: separate lane for big files \(Prefs.metaLanes ? "ON" : "OFF")")
    }

    @objc private func inPlaceChanged(_ sender: NSButton) {
        Prefs.metaInPlace = sender.state == .on
        App.log.info("Metadata: change in place \(Prefs.metaInPlace ? "ON" : "OFF")")
    }

    @objc private func modeChanged(_ sender: NSButton) {
        guard let m = MetaWriteMode(rawValue: sender.tag) else { return }
        Prefs.metaWriteMode = m
        for b in modeRadios { b.state = b.tag == m.rawValue ? .on : .off }
        App.log.info("Metadata: write mode \(m.rawValue)")
    }

    @objc private func sheetRowChanged(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue.replacingOccurrences(of: "sheetRow.", with: "") else { return }
        var r = ThumbnailGrid.sheetRows
        if sender.state == .on {
            if r.count >= 4 { sender.state = .off; NSSound.beep(); return }
            if !r.contains(id) { r.append(id) }
        } else {
            r = r.filter { $0 != id }
        }
        // Kept in the order of the list.
        ThumbnailGrid.sheetRows = ThumbnailGrid.rowChoices.map { $0.id }.filter { r.contains($0) }
        App.log.info("Contact sheet rows: \(ThumbnailGrid.sheetRows.joined(separator: ", "))")
        for w in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] {
            for p in w.panes { p.grid.relayout(); p.grid.needsDisplay = true }
        }
    }

    @objc private func setsChanged(_ sender: NSButton) {
        FileSets.enabled = setsCheck.state == .on
        App.log.info("List view: sets as one row \(FileSets.enabled ? "ON" : "OFF")")
        for w in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] {
            for p in w.panes { p.applySetsSetting() }
        }
    }

    @objc private func metaEditorChanged(_ sender: NSButton) {
        Prefs.photoLabMetaEditor = sender.state == .on
        App.log.info("Contact Sheet: PhotoLab metadata editor \(Prefs.photoLabMetaEditor ? "ON" : "OFF")")
    }

    @objc private func twinChanged(_ sender: NSButton) {
        Prefs.hideJPEGTwins = twinCheck.state == .on
        App.log.info("Contact Sheet: RAW + JPEG + XMP as one \(Prefs.hideJPEGTwins ? "ON" : "OFF")")
        NotificationCenter.default.post(name: .findPrefsChanged, object: nil)
    }

    @objc private func thumbChanged(_ sender: NSPopUpButton) {
        Prefs.thumbMemoryMB = SettingsWindowController.memChoices[max(0, thumbMemPopup.indexOfSelectedItem)]
        Prefs.thumbPrepareScreens = SettingsWindowController.aheadChoices[max(0, thumbAheadPopup.indexOfSelectedItem)]
        Prefs.thumbThreads = SettingsWindowController.threadChoices[max(0, thumbThreadsPopup.indexOfSelectedItem)]
        UserDefaults.standard.set(SettingsWindowController.delayChoices[max(0, previewDelayPopup.indexOfSelectedItem)], forKey: "previewDelayMs")
        UserDefaults.standard.set(SettingsWindowController.previewMemChoices[max(0, previewMemPopup.indexOfSelectedItem)], forKey: "previewMemoryPercent")
        FastPreview.applyMemorySetting()
        ThumbnailGrid.applyMemorySetting()
        App.log.info("Contact Sheet: \(Prefs.thumbMemoryMB) MB, ahead \(Prefs.thumbPrepareScreens) screens, \(Prefs.thumbThreads) at a time")
    }

    @objc private func stepChanged(_ sender: NSButton) {
        Prefs.photoArrowSteps = sender.state == .on
        App.log.info("Contact Sheet: arrow keys in whole rows \(Prefs.photoArrowSteps ? "ON" : "OFF")")
    }

    @objc private func resetClasses(_ sender: Any?) {
        Prefs.colorClassNames = Prefs.defaultColorClassNames
        Prefs.colorClassColors = Prefs.defaultColorClassColors
        for i in 0..<8 {
            classFields[i].stringValue = Prefs.defaultColorClassNames[i]
            classWells[i].color = ThemeManager.color(Prefs.defaultColorClassColors[i])
        }
        showClassNamesPreset(Prefs.defaultColorClassNames)
    }

    // MARK: General

    private func row(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 8
        s.alignment = .centerY
        return s
    }

    private func buildGeneral() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 440))
        startPopup.addItems(withTitles: ["Home folder", "Last folder used", "A folder I choose\u{2026}"])
        startPopup.target = self
        startPopup.action = #selector(startChanged(_:))
        startPathLabel.textColor = NSColor.secondaryLabelColor
        startPathLabel.lineBreakMode = .byTruncatingMiddle
        hiddenCheck.target = self
        hiddenCheck.action = #selector(hiddenChanged(_:))
        foldersCheck.target = self
        foldersCheck.action = #selector(foldersChanged(_:))
        rememberSortCheck.target = self
        rememberSortCheck.action = #selector(rememberSortChanged(_:))
        sizesCheck.target = self
        sizesCheck.action = #selector(sizesChanged(_:))
        for c in [sizesMountedCheck, sizesShareCheck] { c.target = self; c.action = #selector(sizesChanged(_:)) }
        qlCheck.target = self
        qlCheck.action = #selector(qlChanged(_:))
        // alpha.122 (user): one choice for what a new window (Cmd-N) is: List, Contact Sheet, the view last
        // used (List or Contact Sheet - never the combo window) or a combo window.
        cmdNPopup.addItems(withTitles: ["List", "Contact Sheet", "Last used view (List or Contact Sheet)", "Combo Window"])
        cmdNPopup.target = self
        cmdNPopup.action = #selector(cmdNChanged(_:))
        cmdNPopup.toolTip = "The combo window: favourites and a folder tree on the left, the Contact Sheet (tabs) in the middle, the inspector on the right. Cmd-Option-N opens a combo window, or with Combo Window chosen here an ordinary window in List."
        for c in [sideBySideCheck, stackedCheck] { c.target = self; c.action = #selector(splitsChanged(_:)) }
        sideBySideCheck.toolTip = "Off: no Split Right button, and dragging onto a pane's left or right edge doesn't make a new pane there"
        stackedCheck.toolTip = "Off: no Split Down button, and dragging onto a pane's top or bottom edge doesn't make a new pane there"
        dockingCheck.target = self
        dockingCheck.action = #selector(dockingChanged(_:))
        dockingCheck.toolTip = "Off: dragging a window by its title bar only moves it. Panes and tabs can still be dragged by their bars."
        viewerCheck.target = self
        viewerCheck.action = #selector(viewerChanged(_:))
        sheetDockCheck.target = self
        sheetDockCheck.action = #selector(sheetDockChanged(_:))
        globalCheck.target = self
        globalCheck.action = #selector(globalChanged(_:))
        dockEdgePopup.addItems(withTitles: ["Left", "Bottom", "Right"])
        dockEdgePopup.target = self
        dockEdgePopup.action = #selector(globalOptionChanged(_:))
        iconSizePopup.addItems(withTitles: GlobalMode.iconSizes.map { "\($0)" })
        labelPopup.addItems(withTitles: ["Below the icons", "Left of the icons", "Right of the icons"])
        labelPopup.target = self
        labelPopup.action = #selector(globalOptionChanged(_:))
        dockShownCheck.target = self
        dockShownCheck.action = #selector(globalOptionChanged(_:))
        iconSizePopup.target = self
        iconSizePopup.action = #selector(globalOptionChanged(_:))
        for c in [dockHideCheck, drivesCheck] { c.target = self; c.action = #selector(globalOptionChanged(_:)) }
        let globalNote = NSTextField(wrappingLabelWithString: "PhotoLab shows the Desktop folder (and drives) with its thumbnails: drag to arrange or into any app, drop to copy or move in, double-click to open, right-click for more. The dock holds Home, the Desktop, your sidebar favourites, drives, recent folders and the Trash: click to open in PhotoLab, drop items on one to copy or move them there. Finder's own Desktop icons are hidden while PhotoLab runs and come back when it quits (Finder restarts briefly each time).")
        globalNote.textColor = NSColor.secondaryLabelColor
        globalNote.font = NSFont.systemFont(ofSize: 11)
        globalNote.widthAnchor.constraint(equalToConstant: 520).isActive = true
        let globalRow = row([dockShownCheck, dockEdgePopup, NSTextField(labelWithString: "edge"), dockHideCheck])
        let globalRow2 = row([NSTextField(labelWithString: "Icon size:"), iconSizePopup, NSTextField(labelWithString: "Names:"), labelPopup, drivesCheck])
        globalOptions = [globalRow, globalRow2]
        let viewerNote = NSTextField(wrappingLabelWithString: "Finder keeps running for the Desktop, the Trash and ejecting; a folder double-clicked inside a Finder window still opens there. Turning this off gives both back to Finder. Some apps (most Adobe apps among them) ask Finder by name and still go to Finder. Changes apply in other apps once they are quit and opened again.")
        viewerNote.textColor = NSColor.secondaryLabelColor
        viewerNote.font = NSFont.systemFont(ofSize: 11)
        viewerNote.widthAnchor.constraint(equalToConstant: 520).isActive = true
        reopenCheck.target = self
        reopenCheck.action = #selector(reopenChanged(_:))
        pathBottomCheck.target = self
        pathBottomCheck.action = #selector(pathBottomChanged(_:))
        let note = NSTextField(wrappingLabelWithString: "Saved previews, caches and clean-up: see Storage & Maintenance.\n\nReopened windows go back to their position, display and desktop, with their panes, tabs, view modes, sidebar and Info panel. If a display is gone they move to the main one. macOS has no official way for an app to choose a window's desktop; if this macOS refuses, the window opens on the current desktop.\n\nNew windows open in screen quarters: top-left, then top-right, bottom-left, bottom-right. If a window has been moved or resized, the next one opens top-left. With all four taken, a new window reuses the oldest window's quarter.\n\nRemoving an item moves it to the Trash. Only where there is no Trash (most shared volumes), or with File > Delete Immediately, does PhotoLab delete permanently - and only after you confirm, as in Finder. Nothing is ever overwritten.")
        note.textColor = NSColor.secondaryLabelColor
        let stack = NSStackView(views: [
            row([NSTextField(labelWithString: "New windows open at:"), startPopup]),
            startPathLabel,
            row([NSTextField(labelWithString: "New windows (Cmd-N) open in:"), cmdNPopup]),
            sideBySideCheck,
            stackedCheck,
            dockingCheck,
            hiddenCheck,
            foldersCheck,
            rememberSortCheck,
            sizesCheck,
            sizesMountedCheck,
            sizesShareCheck,
            qlCheck,
            sheetDockCheck,
            viewerCheck,
            viewerNote,
            globalCheck,
            globalRow,
            globalRow2,
            globalNote,
            pathBottomCheck,
            reopenCheck,
            note,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        v.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -24),
            note.widthAnchor.constraint(equalToConstant: 520),
            startPathLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
        return v
    }

    private func refreshGeneral() {
        let mode = Prefs.d.string(forKey: Prefs.Key.startMode) ?? "home"
        startPopup.selectItem(at: mode == "last" ? 1 : (mode == "custom" ? 2 : 0))
        startPathLabel.stringValue = mode == "custom" ? (Prefs.d.string(forKey: Prefs.Key.startPath) ?? "") : ""
        startPathLabel.isHidden = mode != "custom"
        hiddenCheck.state = Prefs.showHidden ? .on : .off
        foldersCheck.state = Prefs.foldersFirst ? .on : .off
        rememberSortCheck.state = Prefs.rememberSort ? .on : .off
        sizesCheck.state = Prefs.calculateFolderSizes ? .on : .off
        sizesMountedCheck.state = Prefs.mountedFolderSizes ? .on : .off
        sizesShareCheck.state = Prefs.shareFolderSizes ? .on : .off
        qlCheck.state = Prefs.spaceOpensQuickLook ? .on : .off
        cmdNPopup.selectItem(at: ["list": 0, "photo": 1, "last": 2, "combo": 3][Prefs.newWindowView] ?? 0)
        sideBySideCheck.state = Prefs.allowSideBySide ? .on : .off
        stackedCheck.state = Prefs.allowStacked ? .on : .off
        dockingCheck.state = Prefs.windowDocking ? .on : .off
        viewerCheck.state = DefaultViewer.isOn ? .on : .off
        sheetDockCheck.state = SheetDock.enabled ? .on : .off
        globalCheck.state = GlobalMode.enabled ? .on : .off
        dockEdgePopup.selectItem(at: ["left": 0, "bottom": 1, "right": 2][GlobalMode.dockEdge] ?? 0)
        dockHideCheck.state = GlobalMode.dockAutoHide ? .on : .off
        dockShownCheck.state = GlobalMode.dockShown ? .on : .off
        labelPopup.selectItem(at: ["below": 0, "left": 1, "right": 2][GlobalMode.labelPosition] ?? 0)
        drivesCheck.state = GlobalMode.showDrives ? .on : .off
        iconSizePopup.selectItem(withTitle: "\(GlobalMode.iconSize)")
        for v in globalOptions { for s in v.subviews { (s as? NSControl)?.isEnabled = GlobalMode.enabled } }
        pathBottomCheck.state = BrowserPane.pathBarAtBottom ? .on : .off
        reopenCheck.state = Prefs.reopenWindows ? .on : .off
    }

    @objc private func reopenChanged(_ sender: NSButton) {
        Prefs.reopenWindows = sender.state == .on
        App.log.info("Reopen windows at start: \(Prefs.reopenWindows ? "ON" : "OFF")")
    }

    @objc private func pathBottomChanged(_ sender: NSButton) {
        BrowserPane.pathBarAtBottom = sender.state == .on
        App.log.info("Path bar at the bottom: \(BrowserPane.pathBarAtBottom ? "ON" : "OFF")")
        for w in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] { for p in w.panes { p.applyPathBarPosition() } }
    }

    private var globalOptions: [NSView] = []

    @objc private func globalChanged(_ sender: NSButton) {
        let on = sender.state == .on
        let a = ThemedAlert()
        a.messageText = on ? "Turn on Global PhotoLab Mode?" : "Turn off Global PhotoLab Mode?"
        a.informativeText = on
            ? "Finder restarts once to hide its own Desktop icons, and PhotoLab shows the Desktop and its dock. Let any copying in Finder finish first. When PhotoLab quits, Finder's Desktop comes back."
            : "Finder restarts once to show its own Desktop icons again; PhotoLab's Desktop and dock go away. Let any copying in Finder finish first."
        _ = a.addButton(withTitle: on ? "Turn On" : "Turn Off")
        _ = a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { sender.state = on ? .off : .on; return }
        GlobalMode.enabled = on
        if on { GlobalMode.shared.start(restartFinder: true) } else { GlobalMode.shared.stop(restartFinder: true) }
        refreshGeneral()
    }

    @objc private func globalOptionChanged(_ sender: Any?) {
        let edges = ["left", "bottom", "right"]
        let e = edges[max(0, min(2, dockEdgePopup.indexOfSelectedItem))]
        if e != GlobalMode.dockEdge { GlobalMode.dockEdge = e }
        if (dockHideCheck.state == .on) != GlobalMode.dockAutoHide { GlobalMode.dockAutoHide = dockHideCheck.state == .on }
        if (drivesCheck.state == .on) != GlobalMode.showDrives { GlobalMode.showDrives = drivesCheck.state == .on }
        if let t = iconSizePopup.titleOfSelectedItem, let n = Int(t), n != GlobalMode.iconSize { GlobalMode.iconSize = n }
        let lp = ["below", "left", "right"][max(0, min(2, labelPopup.indexOfSelectedItem))]
        if lp != GlobalMode.labelPosition { GlobalMode.labelPosition = lp }
        if (dockShownCheck.state == .on) != GlobalMode.dockShown { GlobalMode.dockShown = dockShownCheck.state == .on }
        App.log.info("Global PhotoLab Mode options: dock \(GlobalMode.dockEdge), hides \(GlobalMode.dockAutoHide), drives \(GlobalMode.showDrives), icons \(GlobalMode.iconSize)")
    }

    @objc private func sheetDockChanged(_ sender: NSButton) {
        SheetDock.enabled = sender.state == .on
    }

    @objc private func viewerChanged(_ sender: NSButton) {
        let failed = DefaultViewer.set(sender.state == .on)
        if !failed.isEmpty {
            let a = ThemedAlert()
            a.messageText = "macOS did not take every part of that"
            a.informativeText = "Not changed: " + failed.joined(separator: ", ") + ". Nothing else was changed."
            a.runModal()
        }
        sender.state = DefaultViewer.isOn ? .on : .off
    }

    @objc private func cmdNChanged(_ sender: NSPopUpButton) {
        Prefs.newWindowView = ["list", "photo", "last", "combo"][max(0, min(3, sender.indexOfSelectedItem))]
        App.log.info("New windows open in: \(Prefs.newWindowView)")
        (NSApp.delegate as? AppDelegate)?.updateNewWindowMenu()
    }

    @objc private func splitsChanged(_ sender: NSButton) {
        if sender === sideBySideCheck { Prefs.allowSideBySide = sender.state == .on } else { Prefs.allowStacked = sender.state == .on }
        App.log.info("Splits allowed: side by side \(Prefs.allowSideBySide ? "ON" : "OFF"), stacked \(Prefs.allowStacked ? "ON" : "OFF")")
    }

    @objc private func dockingChanged(_ sender: NSButton) {
        Prefs.windowDocking = sender.state == .on
        App.log.info("Window docking: \(Prefs.windowDocking ? "ON" : "OFF")")
    }

    @objc private func qlChanged(_ sender: NSButton) {
        Prefs.spaceOpensQuickLook = sender.state == .on
    }

    @objc private func sizesChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if sender === sizesMountedCheck { Prefs.mountedFolderSizes = on }
        else if sender === sizesShareCheck { Prefs.shareFolderSizes = on; networkSettings.refresh() }
        else { Prefs.calculateFolderSizes = on }
        App.log.info("Folder sizes: local \(Prefs.calculateFolderSizes), mounted drives \(Prefs.mountedFolderSizes), shares \(Prefs.shareFolderSizes)")
    }

    // MARK: Sidebar

    func showSidebarTab() {
        tabs.selectTabViewItem(withIdentifier: "sidebar")
    }

    func showElvisTab() {
        tabs.selectTabViewItem(withIdentifier: "elvis")
    }

    // MARK: alpha.168 (tutorial)

    /// The section shown ("general", "appearance", ...).
    var currentSectionID: String { return tabs.selectedTabViewItem?.identifier as? String ?? "" }

    /// Where a section's title is in the list on the left, on screen (nil: no such section, or not on screen).
    func sectionRectOnScreen(_ id: String) -> NSRect? {
        guard let w = window, w.isVisible else { return nil }
        let i = tabs.indexOfTabViewItem(withIdentifier: id)
        guard i != NSNotFound else { return nil }
        return w.convertToScreen(sections.convert(sections.rowRect(i), to: nil))
    }

    /// The settings page area on screen.
    var pageRectOnScreen: NSRect? {
        guard let w = window, w.isVisible else { return nil }
        return w.convertToScreen(tabs.convert(tabs.bounds, to: nil))
    }

    // MARK: Lockdown (alpha.90)

    private func buildLockdown() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 360))
        let what: [LockdownOp: String] = [
            .delete: "Move to Trash, Delete Immediately, dragging to the Trash, deleting on an FTP server.",
            .copy: "Paste, Copy To, Duplicate, the Copy Queue, copying by drag and drop, FTP upload and download.",
            .move: "Move To, Move Here, New Folder with Selection, moving by drag and drop, moving on an FTP server.",
            .rename: "Renaming in place, Batch Rename, Find & Replace names, renaming on an FTP server.",
        ]
        var views: [NSView] = []
        let intro = NSTextField(wrappingLabelWithString: "Turn off kinds of file change on this Mac - for a Mac with one job, so nothing is changed by accident. Example: the ingest Mac at an event gets No Delete, No Move and No Rename; ingest and card handling still work.")
        intro.widthAnchor.constraint(equalToConstant: 520).isActive = true
        views.append(intro)
        for (i, op) in LockdownOp.all.enumerated() {
            let c = lockdownChecks[i]
            c.target = self
            c.action = #selector(lockdownChanged(_:))
            let d = NSTextField(wrappingLabelWithString: what[op] ?? "")
            d.textColor = NSColor.secondaryLabelColor
            d.font = NSFont.systemFont(ofSize: 11)
            d.widthAnchor.constraint(equalToConstant: 500).isActive = true
            let pair = NSStackView(views: [c, d])
            pair.orientation = .vertical
            pair.alignment = .leading
            pair.spacing = 2
            views.append(pair)
        }
        let note = NSTextField(wrappingLabelWithString: "A safety catch, not a lock: anyone can untick a box here. Ingest (its copies, and erasing a card after a checked ingest when you chose that), metadata, colour classes, ratings and Finder tags are never blocked. Dragging to other apps offers only what is allowed. Plugins are told no when they ask for a blocked change. Each Mac keeps its own setting.")
        note.textColor = NSColor.secondaryLabelColor
        note.widthAnchor.constraint(equalToConstant: 520).isActive = true
        views.append(note)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        v.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -24),
        ])
        return v
    }

    private func refreshLockdown() {
        let rules = Prefs.lockdown
        for (i, op) in LockdownOp.all.enumerated() { lockdownChecks[i].state = rules.blocks(op) ? .on : .off }
    }

    @objc private func lockdownChanged(_ sender: NSButton) {
        var blocked = Set<LockdownOp>()
        for (i, op) in LockdownOp.all.enumerated() where lockdownChecks[i].state == .on { blocked.insert(op) }
        Prefs.lockdown = LockdownRules(blocked)
    }

    private func buildSidebar() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 440))
        sidebarRows.orientation = .vertical
        sidebarRows.alignment = .leading
        sidebarRows.spacing = 6
        recentPopup.addItems(withTitles: (0...20).map { "\($0)" })
        recentPopup.target = self
        recentPopup.action = #selector(recentCountChanged(_:))
        frequentPopup.addItems(withTitles: (0...10).map { "\($0)" })
        frequentPopup.target = self
        frequentPopup.action = #selector(frequentCountChanged(_:))
        let reset = NSButton(title: "Reset Sidebar", target: self, action: #selector(resetSidebar(_:)))
        let note = NSTextField(wrappingLabelWithString: "Tick a section to show it; use the arrows to change the order. In the sidebar, click a section's title to fold it away, and right-click a favourite to move or remove it.")
        note.textColor = NSColor.secondaryLabelColor
        let stack = NSStackView(views: [
            NSTextField(labelWithString: "Sections:"),
            sidebarRows,
            row([NSTextField(labelWithString: "Recent places shown:"), recentPopup]),
            row([NSTextField(labelWithString: "Frequent places shown:"), frequentPopup]),
            reset,
            note,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        v.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -24),
            note.widthAnchor.constraint(equalToConstant: 520),
        ])
        return v
    }

    private func refreshSidebar() {
        for v in sidebarRows.arrangedSubviews {
            sidebarRows.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let order = Prefs.sidebarOrder
        let hidden = Prefs.sidebarHidden
        for (i, sec) in order.enumerated() {
            let check = NSButton(checkboxWithTitle: Prefs.sectionTitles[sec] ?? sec, target: self, action: #selector(sectionToggled(_:)))
            check.identifier = itemID(sec)
            check.state = hidden.contains(sec) ? .off : .on
            check.translatesAutoresizingMaskIntoConstraints = false
            check.widthAnchor.constraint(equalToConstant: 140).isActive = true
            let up = NSButton(title: "\u{2191}", target: self, action: #selector(sectionUp(_:)))
            up.identifier = itemID(sec)
            up.isEnabled = i > 0
            let down = NSButton(title: "\u{2193}", target: self, action: #selector(sectionDown(_:)))
            down.identifier = itemID(sec)
            down.isEnabled = i < order.count - 1
            sidebarRows.addArrangedSubview(row([check, up, down]))
        }
        recentPopup.selectItem(at: Prefs.recentCount)
        frequentPopup.selectItem(at: Prefs.frequentCount)
        restyle()
    }

    @objc private func sectionToggled(_ sender: NSButton) {
        guard let sec = sender.identifier?.rawValue else { return }
        var h = Prefs.sidebarHidden
        if sender.state == .on { h.remove(sec) } else { h.insert(sec) }
        Prefs.sidebarHidden = h
    }

    private func moveSection(_ sec: String, by delta: Int) {
        var o = Prefs.sidebarOrder
        guard let i = o.index(of: sec) else { return }
        let j = i + delta
        guard j >= 0 && j < o.count else { return }
        o.swapAt(i, j)
        Prefs.sidebarOrder = o
    }

    @objc private func sectionUp(_ sender: NSButton) {
        if let sec = sender.identifier?.rawValue { moveSection(sec, by: -1) }
    }

    @objc private func sectionDown(_ sender: NSButton) {
        if let sec = sender.identifier?.rawValue { moveSection(sec, by: 1) }
    }

    @objc private func recentCountChanged(_ sender: NSPopUpButton) {
        Prefs.recentCount = sender.indexOfSelectedItem
    }

    @objc private func frequentCountChanged(_ sender: NSPopUpButton) {
        Prefs.frequentCount = sender.indexOfSelectedItem
    }

    @objc private func resetSidebar(_ sender: Any?) {
        Prefs.sidebarOrder = Prefs.allSections
        Prefs.sidebarHidden = []
        Prefs.sidebarCollapsed = []
        Prefs.recentCount = 6
        Prefs.frequentCount = 5
    }

    @objc private func startChanged(_ sender: NSPopUpButton) {
        switch sender.indexOfSelectedItem {
        case 1:
            Prefs.d.set("last", forKey: Prefs.Key.startMode)
        case 2:
            if let p = FolderChooser.choose(title: "Start Folder", prompt: "Choose", start: Prefs.d.string(forKey: Prefs.Key.startPath),
                                            message: "The folder new PhotoLab windows open in") {
                Prefs.d.set("custom", forKey: Prefs.Key.startMode)
                Prefs.d.set(p, forKey: Prefs.Key.startPath)
            }
        default:
            Prefs.d.set("home", forKey: Prefs.Key.startMode)
        }
        refreshGeneral()
    }

    @objc private func hiddenChanged(_ sender: NSButton) {
        Prefs.showHidden = sender.state == .on
    }

    @objc private func foldersChanged(_ sender: NSButton) {
        Prefs.foldersFirst = sender.state == .on
    }

    @objc private func rememberSortChanged(_ sender: NSButton) {
        Prefs.rememberSort = sender.state == .on
        App.log.info("SETTINGS remember sorting per folder \(Prefs.rememberSort ? "on" : "off")")
    }

    // MARK: Appearance

    private func buildAppearance() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 440))
        themePopup.target = self
        themePopup.action = #selector(themeChosen(_:))
        let saveAs = NSButton(title: "Save As", target: self, action: #selector(saveThemeAs(_:)))
        deleteButton.target = self
        deleteButton.action = #selector(deleteTheme(_:))
        let reset = NSButton(title: "Reset to Graphite", target: self, action: #selector(resetTheme(_:)))

        var leftRows: [NSView] = []
        var rightRows: [NSView] = []
        for (i, r) in roles.enumerated() {
            let well = NSColorWell(frame: NSRect(x: 0, y: 0, width: 44, height: 24))
            well.tag = i
            well.target = self
            well.action = #selector(colorChanged(_:))
            well.isContinuous = true
            well.translatesAutoresizingMaskIntoConstraints = false
            well.widthAnchor.constraint(equalToConstant: 44).isActive = true
            well.heightAnchor.constraint(equalToConstant: 24).isActive = true
            wells.append(well)
            let label = NSTextField(labelWithString: r.title)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: 130).isActive = true
            let rv = row([label, well])
            if i < 5 { leftRows.append(rv) } else { rightRows.append(rv) }
        }
        let left = NSStackView(views: leftRows)
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 8
        let right = NSStackView(views: rightRows)
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 8
        let colors = row([left, right])
        colors.spacing = 40
        colors.alignment = .top

        fontPopup.addItem(withTitle: "System Font")
        fontPopup.menu?.addItem(NSMenuItem.separator())
        fontPopup.addItems(withTitles: NSFontManager.shared.availableFontFamilies.sorted())
        fontPopup.target = self
        fontPopup.action = #selector(fontChanged(_:))
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeChanged(_:))
        sizeSlider.numberOfTickMarks = 9
        sizeSlider.allowsTickMarkValuesOnly = true
        sizeSlider.isContinuous = true
        sizeSlider.translatesAutoresizingMaskIntoConstraints = false
        sizeSlider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        densityPopup.addItems(withTitles: ["Compact", "Regular", "Spacious"])
        densityPopup.target = self
        densityPopup.action = #selector(densityChanged(_:))
        darkCheck.target = self
        darkCheck.action = #selector(darkChanged(_:))

        let hint = NSTextField(wrappingLabelWithString: "Changes apply to all PhotoLab windows immediately and are remembered. Save As keeps a named copy you can switch back to.")
        hint.textColor = NSColor.secondaryLabelColor

        // 0.16: the finish - Depth, Glow, Glass, Dim. All at 0 = the flat look of earlier versions.
        var finishRows: [NSView] = []
        let finishTitles = ["Depth (light on bars, shadows)", "Glow (selection, focused pane)", "Glass (sidebar, Info panel)", "Dim panes not in use",
                            "Glass (file lists, thumbnails)"]
        let finishValues = [Prefs.finishDepth, Prefs.finishGlow, Prefs.finishGlass, Prefs.finishDim, Prefs.finishContentGlass]
        for i in 0..<5 {
            let label = NSTextField(labelWithString: finishTitles[i])
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: 210).isActive = true
            let s = NSSlider(value: Double(finishValues[i]), minValue: 0, maxValue: i == 3 ? 60 : 100, target: self, action: #selector(finishChanged(_:)))
            s.tag = i
            s.isContinuous = true
            s.translatesAutoresizingMaskIntoConstraints = false
            s.widthAnchor.constraint(equalToConstant: 180).isActive = true
            let value = NSTextField(labelWithString: "\(finishValues[i])")
            value.translatesAutoresizingMaskIntoConstraints = false
            value.widthAnchor.constraint(equalToConstant: 36).isActive = true
            finishSliders.append(s)
            finishLabels.append(value)
            finishRows.append(row([label, s, value]))
        }
        let flat = NSButton(title: "All to 0 (flat)", target: self, action: #selector(finishFlat(_:)))
        let standard = NSButton(title: "Standard", target: self, action: #selector(finishStandard(_:)))
        let speed = NSButton(title: "Test Drawing Speed", target: self, action: #selector(testDrawingSpeed(_:)))
        speed.toolTip = "Scrolls the front PhotoLab window's list or thumbnails by itself for a moment and times the drawing"
        finishRows.append(row([flat, standard, speed]))
        // 0.17.1: macOS's own setting turns every see-through effect into plain grey.
        if Finish.systemReducesTransparency {
            let warn = NSTextField(wrappingLabelWithString: "Glass can't show the desktop on this Mac: \"Reduce transparency\" is on in System Preferences > Accessibility > Display (it makes every see-through panel plain grey). Turn it off there to see Glass.")
            warn.textColor = ThemeManager.shared.warning
            warn.translatesAutoresizingMaskIntoConstraints = false
            warn.widthAnchor.constraint(equalToConstant: 520).isActive = true
            finishRows.append(warn)
        }
        let finish = NSStackView(views: finishRows)
        finish.orientation = .vertical
        finish.alignment = .leading
        finish.spacing = 6

        // alpha.84 (user): your own icons for folders, drives and other places
        let iconsTitle = NSTextField(labelWithString: "Icons")
        iconsTitle.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        let iconsBlurb = NSTextField(wrappingLabelWithString: "Drop a picture on an icon to use it instead, everywhere in PhotoLab (lists, thumbnails, sidebar, path bar, Info, the PhotoLab Desktop and dock). The picture must be at least \(CustomIcons.minimumPixels) x \(CustomIcons.minimumPixels) pixels (a square PNG with a transparent background works best; other shapes are fitted in the middle). PhotoLab makes an icon file with every size macOS uses, Retina ones included. Right-click an icon to go back to the standard one. Finder keeps its own icons.")
        iconsBlurb.textColor = NSColor.secondaryLabelColor
        iconsBlurb.font = NSFont.systemFont(ofSize: 11)
        iconsBlurb.translatesAutoresizingMaskIntoConstraints = false
        iconsBlurb.widthAnchor.constraint(equalToConstant: 520).isActive = true
        var iconCells: [NSView] = []
        for k in IconKind.all {
            let w = IconWell(kind: k)
            w.onDrop = { [weak self] url in self?.customIconDropped(k, url) }
            let m = NSMenu()
            let ri = NSMenuItem(title: "Use the Standard Icon", action: #selector(customIconReset(_:)), keyEquivalent: "")
            ri.target = self
            ri.representedObject = k.rawValue
            m.addItem(ri)
            w.menu = m
            iconWells.append(w)
            let l = NSTextField(labelWithString: k.title)
            l.font = NSFont.systemFont(ofSize: 10)
            l.alignment = .center
            let cellStack = NSStackView(views: [w, l])
            cellStack.orientation = .vertical
            cellStack.spacing = 3
            cellStack.translatesAutoresizingMaskIntoConstraints = false
            cellStack.widthAnchor.constraint(equalToConstant: 84).isActive = true
            iconCells.append(cellStack)
        }
        var iconRows: [NSView] = []
        var i0 = 0
        while i0 < iconCells.count {
            // alpha.104 (user: the Applications icon was not to be found): 4 a row, so every well fits the page
            let r = NSStackView(views: Array(iconCells[i0..<min(i0 + 4, iconCells.count)]))
            r.orientation = .horizontal
            r.alignment = .top
            r.spacing = 8
            r.setHuggingPriority(.required, for: .horizontal)
            iconRows.append(r)
            i0 += 4
        }
        let icons = NSStackView(views: [iconsTitle, iconsBlurb] + iconRows)
        icons.orientation = .vertical
        icons.alignment = .leading
        icons.spacing = 8

        let stack = NSStackView(views: [
            row([NSTextField(labelWithString: "Theme:"), themePopup, saveAs, deleteButton, reset]),
            colors,
            row([NSTextField(labelWithString: "Font:"), fontPopup]),
            row([NSTextField(labelWithString: "Text size:"), sizeSlider, sizeLabel]),
            row([NSTextField(labelWithString: "Row spacing:"), densityPopup]),
            darkCheck,
            finish,
            icons,
            hint,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        v.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),
            hint.widthAnchor.constraint(equalToConstant: 520),
        ])
        return v
    }

    private var iconWells: [IconWell] = []

    private func customIconDropped(_ k: IconKind, _ url: URL) {
        if let why = CustomIcons.shared.set(k, from: url) {
            let a = ThemedAlert()
            a.messageText = "That picture can't be used for \(k.title.lowercased())"
            a.informativeText = why
            a.runModal()
        }
        for w in iconWells { w.needsDisplay = true }
    }

    @objc private func customIconReset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let k = IconKind(rawValue: raw) else { return }
        CustomIcons.shared.reset(k)
        for w in iconWells { w.needsDisplay = true }
    }

    private func refreshThemePopup() {
        themePopup.removeAllItems()
        let all = App.themes.allThemes()
        themePopup.addItems(withTitles: all.map { $0.name })
        if themePopup.item(withTitle: working.name) == nil {
            themePopup.addItem(withTitle: working.name)
        }
        themePopup.selectItem(withTitle: working.name)
        let isPreset = Theme.presets.contains { $0.name == working.name }
        let isSaved = App.themes.savedThemes().contains { $0.name == working.name }
        deleteButton.isEnabled = !isPreset && isSaved
    }

    /// Put every control back in step with `working`.
    private var finishSliders: [NSSlider] = []
    private var finishLabels: [NSTextField] = []

    private func setFinish(_ v: [Int]) {
        Prefs.finishDepth = v[0]
        Prefs.finishGlow = v[1]
        Prefs.finishGlass = v[2]
        Prefs.finishDim = v[3]
        Prefs.finishContentGlass = v[4]
        for i in 0..<min(5, finishSliders.count) {
            finishSliders[i].doubleValue = Double(v[i])
            finishLabels[i].stringValue = "\(v[i])"
        }
        NotificationCenter.default.post(name: .findFinishChanged, object: nil)
    }

    @objc private func finishChanged(_ sender: NSSlider) {
        var v = [Prefs.finishDepth, Prefs.finishGlow, Prefs.finishGlass, Prefs.finishDim, Prefs.finishContentGlass]
        guard sender.tag >= 0 && sender.tag < 5 else { return }
        v[sender.tag] = Int(sender.doubleValue.rounded())
        setFinish(v)
        if let e = NSApp.currentEvent, e.type == .leftMouseUp {
            App.log.info("Finish: depth \(v[0]), glow \(v[1]), glass \(v[2]), dim \(v[3]), glass behind lists \(v[4])")
        }
    }

    @objc private func finishFlat(_ sender: Any?) {
        setFinish([0, 0, 0, 0, 0])
        App.log.info("Finish: all 0 (flat)")
    }

    @objc private func finishStandard(_ sender: Any?) {
        setFinish([60, 40, 60, 20, 0])
        App.log.info("Finish: standard (60, 40, 60, 20, 0)")
    }

    /// Scroll the front Find window's list or thumbnails by itself and time the drawing.
    @objc private func testDrawingSpeed(_ sender: Any?) {
        guard let c = NSApp.orderedWindows.compactMap({ $0.windowController as? BrowserWindowController }).first else {
            let a = ThemedAlert()
            a.messageText = "Open a PhotoLab window first"
            a.informativeText = "The test scrolls a PhotoLab window's list or thumbnails (best: a big folder in the Contact Sheet)."
            a.addButton(withTitle: "OK")
            a.runModal()
            return
        }
        let r = c.pane.drawingSpeedTest()
        let fps = r.ms > 0 ? Double(r.frames) * 1000 / r.ms : 0
        let line = "Drawing speed: \(r.frames) steps in \(Int(r.ms)) ms = \(Int(fps)) frames per second (\(r.what); depth \(Prefs.finishDepth), glow \(Prefs.finishGlow), glass \(Prefs.finishGlass), dim \(Prefs.finishDim))"
        App.log.info(line)
        let a = ThemedAlert()
        a.alertStyle = fps >= 30 ? .informational : .warning
        a.messageText = fps >= 50 ? "Smooth: \(Int(fps)) frames per second" : (fps >= 30 ? "Fine: \(Int(fps)) frames per second" : "Slow: \(Int(fps)) frames per second")
        a.informativeText = line + (fps < 30 ? "\n\nTry lowering Glass first, then Depth: they cost the most. All to 0 draws as before 0.16." : "")
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    private func refreshAppearance() {
        refreshThemePopup()
        for (i, r) in roles.enumerated() where i < wells.count {
            wells[i].color = ThemeManager.color(r.get(working))
        }
        if working.fontFamily.isEmpty || fontPopup.item(withTitle: working.fontFamily) == nil {
            fontPopup.selectItem(at: 0)
        } else {
            fontPopup.selectItem(withTitle: working.fontFamily)
        }
        sizeSlider.doubleValue = working.fontSize
        sizeLabel.stringValue = "\(Int(working.fontSize)) pt"
        densityPopup.selectItem(at: working.density)
        darkCheck.state = working.dark ? .on : .off
        // PhotoLab "Native": macOS decides light or dark (System Settings), so this box does nothing then.
        darkCheck.isEnabled = working.name != Theme.nativeName
    }

    /// Editing a preset turns it into "Custom" so the preset itself stays as shipped.
    private func markEdited() {
        if Theme.presets.contains(where: { $0.name == working.name }) {
            working.name = "Custom"
        }
    }

    private func applyWorking() {
        ThemeManager.shared.apply(working)
        refreshThemePopup()
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        guard sender.tag >= 0 && sender.tag < roles.count else { return }
        markEdited()
        roles[sender.tag].set(&working, ThemeManager.hex(of: sender.color))
        applyWorking()
    }

    @objc private func fontChanged(_ sender: NSPopUpButton) {
        markEdited()
        working.fontFamily = sender.indexOfSelectedItem == 0 ? "" : (sender.titleOfSelectedItem ?? "")
        applyWorking()
    }

    @objc private func sizeChanged(_ sender: NSSlider) {
        let v = Double(Int(sender.doubleValue.rounded()))
        sizeLabel.stringValue = "\(Int(v)) pt"
        if v == working.fontSize { return }
        markEdited()
        working.fontSize = v
        applyWorking()
    }

    @objc private func densityChanged(_ sender: NSPopUpButton) {
        markEdited()
        working.density = max(0, min(2, sender.indexOfSelectedItem))
        applyWorking()
    }

    @objc private func darkChanged(_ sender: NSButton) {
        markEdited()
        working.dark = sender.state == .on
        applyWorking()
    }

    @objc private func themeChosen(_ sender: NSPopUpButton) {
        guard let name = sender.titleOfSelectedItem else { return }
        if let t = App.themes.allThemes().first(where: { $0.name == name }) {
            working = t
            applyWorking()
            refreshAppearance()
        }
    }

    @objc private func saveThemeAs(_ sender: Any?) {
        let a = ThemedAlert()
        a.messageText = "Save theme as"
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = working.name == "Custom" ? "" : working.name
        a.accessoryView = field
        a.window.initialFirstResponder = field
        if a.runModal() != .alertFirstButtonReturn { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name == "Custom" || Theme.presets.contains(where: { $0.name == name }) {
            let e = ThemedAlert()
            e.messageText = "Please choose a different name"
            e.informativeText = "The built-in theme names and \"Custom\" are reserved."
            e.runModal()
            return
        }
        working.name = name
        if App.themes.save(working) {
            applyWorking()
            refreshAppearance()
        } else {
            let e = ThemedAlert()
            e.messageText = "The theme could not be saved"
            e.runModal()
        }
    }

    @objc private func deleteTheme(_ sender: Any?) {
        let name = working.name
        let a = ThemedAlert()
        a.messageText = "Delete the theme \"\(name)\"?"
        a.informativeText = "Only the saved theme is removed. PhotoLab switches back to Graphite."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        if a.runModal() != .alertFirstButtonReturn { return }
        App.themes.delete(named: name)
        working = Theme.graphite
        applyWorking()
        refreshAppearance()
    }

    @objc private func resetTheme(_ sender: Any?) {
        working = Theme.graphite
        applyWorking()
        refreshAppearance()
    }
}
