// BrowserPhoto.swift
// View modes (list / thumbnails / photography), the grid's wiring, photo filters, and the photo tools:
// Contact Sheet, Compare. Read-only apart from saving a contact sheet (FileOperations).

import AppKit

extension BrowserPane {

    func setUpGrid() {
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.verticalScroller = ThemedScroller()
        gridScroll.drawsBackground = true
        gridScroll.borderType = .noBorder
        grid.autoresizingMask = [.width]
        grid.thumbSize = CGFloat(Prefs.thumbSize)
        photoBar.sizeSlider.doubleValue = Prefs.thumbSize
        grid.onSelectionChanged = { [weak self] paths in
            guard let s = self else { return }
            s.syncingSelection = true
            s.list.select(paths: paths, scroll: true)
            s.syncingSelection = false
        }
        grid.quickLook = list.quickLook
        grid.onOpen = { [weak self] e in self?.openClicked(e) }
        // alpha.28: a Photography-mode drag finds the twins and sidecars that go along in this listing.
        grid.onFolderNames = { [weak self] in
            guard let s = self, !s.list.loading else { return [:] }
            var out: [String: [String]] = [:]
            for e in s.list.rootEntries { out[Paths.parent(e.path), default: []].append(e.name) }
            return out
        }
        grid.onSpace = { [weak self] in
            guard let s = self else { return }
            // alpha.93 (user): several pictures selected - the preview moves only among them
            let wasOpen = FastPreview.shared.isVisible
            FastPreview.shared.nextFromSheet = true     // alpha.168: the grid is the list's; the sheet keeps its range
            s.list.previewSelection()
            FastPreview.shared.nextFromSheet = false
            if !wasOpen && FastPreview.shared.isVisible { FastPreview.shared.startRange(s.grid.selectedPaths) }
        }
        grid.onPreviewStep = { d in FastPreview.shared.stepRange(d) }
        grid.onBusyChanged = { [weak self] busy in
            guard let s = self else { return }
            if busy { s.thumbSpinner.startAnimation(nil) } else { s.thumbSpinner.stopAnimation(nil) }
        }
        // 0.18.16: the photo bar wraps onto more rows in a narrow pane and gets the height it needs.
        photoBar.onHeightNeeded = { [weak self] h in
            guard let s = self, s.viewMode != "list" else { return }
            if s.photoBarHeight.constant != h { s.photoBarHeight.constant = h }
        }
        // 0.18.15: I opens Edit Metadata for the selected pictures (list and thumbnails).
        let keyI: () -> Bool = { [weak self] in
            guard let s = self, !s.selectedPictures.isEmpty else { return false }
            s.editMetadata(nil)
            return true
        }
        grid.onKeyI = keyI
        list.table.onKeyI = keyI
        // alpha.149 (user): Shift-F in Elvis - the selected assets revealed in a new tab
        let shiftF: () -> Bool = { [weak self] in
            guard let s = self, ElvisCatalog.isElvis(s.currentPath), s.ftpBrowser == nil else { return false }
            s.revealInNewTab(nil)
            return true
        }
        grid.onShiftF = shiftF
        list.table.onShiftF = shiftF
        grid.onOptionSpace = { [weak self] in self?.list.table.onOptionSpace?() }
        grid.onEscape = { [weak self] in
            guard let s = self else { return false }
            if s.list.table.onEscape?() == true { return true }
            // alpha.97 (user): Esc hides the Contact Sheet window (its tabs kept for the next time it opens);
            // the window before it comes forward. Cmd-W still closes it.
            // alpha.100: only the floating sheet hides; Esc in a docked sheet does nothing.
            // alpha.106: the floating Contact Sheet window, while this pane shows a Contact Sheet.
            if s.isContactSheet, s.host?.isFloatingSheet == true, let w = s.window { (NSApp.delegate as? AppDelegate)?.hideContactSheet(w); return true }
            return false
        }
        grid.onRename = { [weak self] in self?.tableRename() }
        grid.onTab = { [weak self] in
            guard let s = self, s.hasPartner else { return false }
            s.switchToOtherPane(nil)
            return true
        }
        list.table.onTab = grid.onTab
        grid.onGoUp = { [weak self] in self?.tableGoUp() }
        grid.contextMenu = { [weak self] in return self?.tableContextMenu() }
        grid.dropFolder = { [weak self] in return self?.dropFolder }
        grid.onDrop = { [weak self] paths, dest, move in self?.dropFiles(paths, into: dest, move: move) }
        grid.onGoTo = { [weak self] path, isDir in self?.goToShared(path, isDir: isDir) }
        // alpha.88: contact sheet and combo windows: dropped items can be opened instead of copied.
        grid.registerForDraggedTypes(FileDrag.types + [ComboSidebar.folderType])
        // alpha.106 (user): no Copy / Move - Open question any more (drops on the bar open tabs); only the empty
        // combo sheet, which has nothing to copy into, opens what is dropped on it.
        grid.offersOpen = { [weak self] in return self?.isEmptySheet ?? false }
        grid.openOnly = { [weak self] in return self?.isEmptySheet ?? false }
        grid.onOpenDrop = { [weak self] paths in self?.openDropped(paths) }
        grid.onDraggedToTrash = { [weak self] paths in self?.trashDragged(paths) }
        photoBar.onSizeChanged = { [weak self] v in
            Prefs.thumbSize = Double(v)
            self?.grid.thumbSize = v
        }
        photoBar.onFilterChanged = { [weak self] f in
            guard let s = self else { return }
            s.photoFilter = f
            s.refreshGrid()
        }
        photoBar.onContactSheet = { [weak self] in self?.makeContactSheet(nil) }
        photoBar.onCompare = { [weak self] in self?.compareSelected(nil) }
        photoBar.onRate = { [weak self] n in self?.rateSelected(n) }
        photoBar.onEditMetadata = { [weak self] in self?.editMetadata(nil) }
        photoBar.onMetadataTemplate = { [weak self] in self?.metadataTemplate(nil) }
        grid.onRate = { [weak self] n in self?.rateSelected(n) }
        grid.onRotate = { [weak self] t in self?.rotateSelected(t) }
        grid.onRateOne = { [weak self] _, n in self?.rateSelected(n) }   // the grid selected that picture first
        grid.onColorClass = { [weak self] n in self?.colorClassSelected(n) }
        photoBar.onColorClass = { [weak self] n in self?.colorClassSelected(n) }
        photoBar.onSubfolders = { [weak self] on in self?.setIncludeSubfolders(on) }
        photoBar.onSortChanged = { [weak self] in self?.refreshGrid() }
        // alpha.73: a picture turned (here, in another pane, or its Undo): its tile is drawn again.
        sortObserver = NotificationCenter.default.addObserver(forName: ThumbnailGrid.turnedNote, object: nil, queue: .main) { [weak self] _ in
            guard let s = self, s.viewMode != "list" else { return }
            s.grid.needsDisplay = true
            s.grid.needsLayout = true
        }
        applyViewMode(focus: false)
    }

    // MARK: View mode

    @objc func viewButtonClicked(_ sender: Any?) {
        setViewMode(viewButtons.selectedSegment == 1 ? "photo" : "list")
    }

    func applyViewMode(focus: Bool) {
        if isFTP { return }   // an FTP pane has its own list
        applyDirsOnly()       // alpha.143: the list view's Dirs Only
        // Leaving Photography mode ends Include subfolders.
        if viewMode != "photo" && (subfoldersOn || recursiveRoot != nil) {
            subfoldersOn = false
            photoBar.setSubfolders(false)
            stopRecursive(reload: true)
        }
        let gridOn = viewMode != "list"
        viewButtons.selectedSegment = gridOn ? 1 : 0
        list.scroll.isHidden = gridOn
        list.viewportChanged()       // alpha.89: the list's open folders are watched only while it shows
        gridScroll.isHidden = !gridOn
        photoBar.isHidden = !gridOn
        includeLabel.isHidden = viewMode != "photo"      // alpha.90: Include menu in the Contact Sheet only
        includePopup.isHidden = viewMode != "photo"
        photoBar.setPhotoMode(viewMode == "photo")
        photoBar.layoutSubtreeIfNeeded()
        photoBarHeight.constant = gridOn ? photoBar.neededHeight : 0
        grid.photoMode = viewMode == "photo"
        // 0.18.9: ExifTool kept ready while this pane is in Photography Mode (Settings > ExifTool Behavior).
        let paneID = "\(ObjectIdentifier(self).hashValue)"
        if viewMode == "photo" { ExifToolKeeper.paneEnteredPhotography(paneID) } else { ExifToolKeeper.paneLeftPhotography(paneID) }
        // Photography mode: the thumbnail area gets a clear blue outline.
        photoOutline.isHidden = true   // PhotoLab: no frame around the thumbnails (user, 2026-11-28)
        photoOutline.needsDisplay = true
        if focus { window?.makeFirstResponder(gridOn ? grid as NSView : list.table as NSView) }
        applySetsSetting()
        elvisViewModeChanged()                // alpha.138: Elvis is asked again if this view's order differs
        if viewMode != "photo" {
            PhotoFactsStore.shared.cancel()
            photoFacts = [:]
            photoFactsFolder = ""
        }
        refreshGrid()
    }

    /// PhotoLab: sets (RAW + JPEG + XMP) are one row in the list view; the thumbnail views show files.
    func applySetsSetting() {
        let sets = viewMode == "list" && FileSets.enabled && !ElvisCatalog.isElvis(currentPath)   // alpha.149: not in Elvis
        if list.groupSets != sets { list.groupSets = sets; list.regroup(); updateStatus() }
    }

    /// "list" or "photo" - the Contact Sheet (alpha.106, user: Thumbnails and Contact Sheet are one view
    /// again, called Contact Sheet; "sheet" and "grid" from earlier versions mean it too). Every tab stays;
    /// a tab's Subfolders switch is kept in List and applies again in the Contact Sheet.
    func setViewMode(_ mode: String) {
        let m = mode == "list" ? "list" : "photo"
        if viewMode == m { return }
        rememberScroll()
        viewMode = m
        Prefs.viewMode = m
        Log.shared?.info("View mode: \(m == "list" ? "list" : "contact sheet")")
        applyViewMode(focus: true)          // List: a Subfolders view ends (the tab keeps its switch)
        updateTabBar()                      // a Contact Sheet always shows its tabs
        if m == "photo", active < tabs.count, tabs[active].recursive, ftpBrowser == nil {
            setContactSheetRecursive(true, folderShown: true)
        }
    }

    @objc func viewAsList(_ sender: Any?) { setViewMode("list") }
    @objc func viewAsThumbnails(_ sender: Any?) { setViewMode("photo") }
    @objc func viewPhotography(_ sender: Any?) { setViewMode("photo") }

    // PhotoLab: while the preview shows a picture, Cmd = / Cmd - zoom it instead.
    @objc func largerThumbnails(_ sender: Any?) { if FastPreview.shared.stepZoom(up: true) { return }; stepThumbs(1.25) }
    @objc func smallerThumbnails(_ sender: Any?) { if FastPreview.shared.stepZoom(up: false) { return }; stepThumbs(0.8) }

    private func stepThumbs(_ k: Double) {
        let v = min(480, max(80, Prefs.thumbSize * k))
        Prefs.thumbSize = v
        photoBar.sizeSlider.doubleValue = v
        grid.thumbSize = CGFloat(v)
    }

    // MARK: Grid contents

    /// The pane changed size: re-flow the thumbnails.
    func refreshGridLayout() {
        guard viewMode != "list" else { return }
        grid.relayout()
        grid.needsDisplay = true
    }

    func refreshGrid() {
        guard viewMode != "list" else { return }
        let elvis = ElvisCatalog.isElvis(currentPath)
        photoBar.setElvisSort(elvis ? elvisSort : nil)        // alpha.138: Elvis's orders in Elvis
        photoBar.setElvisMode(elvis)                            // alpha.143: only the tools that work in Elvis
        if elvis { photoBar.setElvisFilter(elvisFilter) }      // alpha.154: this pane's Search for, stars, No Vault
        if !elvis && photoBar.folder != currentPath { photoBar.applyFolderSort(currentPath) }   // alpha.102: per-folder order
        let all = list.shownRootEntries   // PhotoLab: the filter (Cmd-F) applies to the thumbnails too
        // Sidecars pair with pictures in their own folder (search results and Include subfolders mix folders).
        let withSidecar: Set<String>
        if list.resultsMode {
            withSidecar = PhotoTree.picturesWithSidecars(all)
        } else {
            let assoc = Sidecars.associate(all.filter { $0.kind != .directory }.map { $0.name })
            withSidecar = Set(assoc.pairs.keys.map { Paths.join(currentPath, $0) })
        }
        grid.sidecarPaths = elvis ? [] : withSidecar     // alpha.149: no sidecar marks in Elvis (each file shows)
        grid.folderRoot = recursiveRoot
        var shown: [FileEntry] = []
        var photosTotal = 0
        var waiting = 0
        var twinBadges: [String: String] = [:]
        var hiddenTwins = Set<String>()
        if viewMode == "photo" && Prefs.hideJPEGTwins && !elvis {     // alpha.149 (user): Elvis shows every file on its own
            // alpha.131: one tile per picture (PictureGroups, the List's rule too): the RAW (or DNG) is shown
            // with a badge ("NEF+JPG"), its JPG / HEIC and its sidecar are behind it.
            var byFolder: [String: [String]] = [:]
            for e in all where e.kind == .file { byFolder[Paths.parent(e.path), default: []].append(e.name) }
            for (dir, names) in byFolder {
                for g in PictureGroups.groups(names) {
                    if let b = PictureGroups.badge(g) { twinBadges[Paths.join(dir, g[0])] = b }
                    for n in g.dropFirst() { hiddenTwins.insert(Paths.join(dir, n)) }
                }
            }
        }
        grid.twinBadges = twinBadges
        if viewMode == "photo" {
            if !elvis { loadFactsIfNeeded(all) }     // alpha.138: Elvis items are not files to read
            photoBar.updateFormats(all.filter { !$0.isFolderLike }.map { $0.name })
            rebuildIncludeMenu(all)
            for e in all {
                if e.isFolderLike { if include.folders && recursiveRoot == nil { shown.append(e) }; continue }   // alpha.106: folders too
                // alpha.149 (user): in Elvis every asset shows, each on its own (RAW, JPEG, XMP ...) - as in the Elvis
                // Browser and Elvis's web client; Include and the picture filters are about files on the drive
                if elvis { shown.append(e); if PhotoFormats.isImage(e.name) { photosTotal += 1 }; continue }
                if hiddenTwins.contains(e.path) { continue }
                let ext = Paths.fileExtension(e.name).lowercased()
                // Contact sheets made by Find belong with the pictures (unless PDFs are switched off).
                if e.kind == .file && ext == "pdf" && e.name.contains("Contact Sheet") && include.overrides["pdf"] != false {
                    shown.append(e)
                    continue
                }
                // alpha.90 (user): Include - other file types when switched on (not while the pictures are
                // filtered by stars, labels or type: those filters are about pictures)
                guard PhotoFormats.isImage(e.name) else {
                    if include.shows(ext: ext) && !photoFilter.isActive { shown.append(e) }
                    continue
                }
                if !include.shows(ext: ext) { continue }
                photosTotal += 1
                switch photoFilter.verdict(name: e.name, hasSidecar: withSidecar.contains(e.path), facts: photoFacts[e.path]) {
                case .show: shown.append(e)
                case .waiting: waiting += 1
                case .hide: break
                }
            }
            grid.facts = photoFacts
            // alpha.35 (user): Photography mode's own order (Sort on the bar), not the list view's.
            // P25: description search results keep their order (best match first).
            // alpha.138: Elvis's lists stay in Elvis's order (asked for with the Sort menu)
            if !list.scoreResults && !elvis {
                shown = PhotoSort.sorted(shown, by: photoBar.sortKey, descending: photoBar.sortDescending, facts: photoFacts)
            }
        } else {
            shown = all
            grid.facts = [:]
        }
        // alpha.93 (user): a picture that leaves the sheet (its new stars or colour no longer pass the filter)
        // hands the selection to the one before it - or after it, at the start - so you keep your place.
        let wasShown = grid.entries.map { $0.path }
        var handedOn: String? = nil
        var sel = list.selectedPaths()
        let nowShown = Set(shown.map { $0.path })
        if viewMode == "photo", !sel.isEmpty, !wasShown.isEmpty, !sel.contains(where: { nowShown.contains($0) }),
            let i = wasShown.firstIndex(where: { sel.contains($0) }) {
            let before = wasShown[..<i].reversed().first { nowShown.contains($0) }
            let after = wasShown[(i + 1)...].first { nowShown.contains($0) && !sel.contains($0) }
            if let p = before ?? after {
                sel = [p]
                list.select(paths: [p], scroll: false)
                handedOn = p
            }
        }
        grid.setEntries(shown, selected: sel)
        if let p = handedOn, let idx = shown.firstIndex(where: { $0.path == p }) { grid.scrollTo(idx) }
        updateStatus()
        let shownKey = list.resultsMode ? "results" : currentPath
        if !list.loading && gridShownPath != shownKey {
            gridShownPath = shownKey
            grid.relayout()
            let clip = gridScroll.contentView
            var y: CGFloat = 0
            if let ps = pendingScroll, ps.path == currentPath { y = ps.y }
            pendingScroll = nil
            let maxY = max(0, grid.frame.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
            gridScroll.reflectScrolledClipView(clip)
            if y == 0, let first = grid.selection.first { grid.scrollTo(first) }
        }
        if viewMode == "photo" {
            // Only progress while details are being read (no picture tally).
            var t = ""
            if factsProgress.total > 0 && factsProgress.done < factsProgress.total {
                t = "Reading details \(factsProgress.done)/\(factsProgress.total)"
            }
            if waiting > 0 { t += (t.isEmpty ? "" : "  \u{00B7}  ") + "\(waiting) waiting for details" }
            _ = photosTotal
            photoBar.status.stringValue = t
        } else {
            photoBar.status.stringValue = ""
        }
    }

    // MARK: Include (alpha.90)

    /// The Include menu: Folders, Photos (every picture type), then each file type present, with counts.
    func rebuildIncludeMenu(_ all: [FileEntry]) {
        // alpha.122 (user): while the menu is open, only its ticks and title follow; it is made again when it closes.
        includeMenuState.lastAll = all
        if includeMenuState.isOpen {
            includeMenuState.pending = all
            syncOpenIncludeMenu(all)
            return
        }
        includeMenuState.pending = nil
        let files = all.filter { !$0.isFolderLike }
        let folders = all.filter { $0.isFolderLike }.count
        let types = SheetInclude.typesPresent(files.map { $0.name })
        let present = types.map { $0.ext }
        let m = NSMenu()
        m.autoenablesItems = false
        m.delegate = includeMenuState
        includeMenuState.pane = self
        m.addItem(withTitle: includeMenuTitle(all), action: nil, keyEquivalent: "")
        // Ticks are checkboxes inside the menu (alpha.122): clicking one doesn't close it.
        func check(_ title: String, _ kind: IncludeMenuState.Kind, _ sel: Selector, indent: Int = 0) {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.view = IncludeCheckRow(title: title, kind: kind, indent: indent, target: self, action: sel)
            m.addItem(i)
        }
        func add(_ title: String, _ sel: Selector, _ rep: Any? = nil) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            i.representedObject = rep
            m.addItem(i)
        }
        check("Folders  (\(folders))", .folders, #selector(includeToggleFolders(_:)))
        let picCount = types.filter { SheetInclude.isPicture($0.ext) }.reduce(0) { $0 + $1.count }
        check("Photos  (\(picCount))", .photos, #selector(includeTogglePhotos(_:)))
        for t in types where SheetInclude.isPicture(t.ext) {
            check("\(t.ext.uppercased())  (\(t.count))", .type(t.ext), #selector(includeToggleType(_:)), indent: 1)
        }
        let rest = types.filter { !SheetInclude.isPicture($0.ext) }
        if !rest.isEmpty {
            m.addItem(NSMenuItem.separator())
            for t in rest {
                let name = t.ext.isEmpty ? "No extension" : t.ext.uppercased()
                check("\(name)  (\(t.count))", .type(t.ext), #selector(includeToggleType(_:)))
            }
        }
        m.addItem(NSMenuItem.separator())
        add("Include Everything", #selector(includeAll(_:)), present)
        add("Photos and Folders Only", #selector(includeReset(_:)))
        includePopup.menu = m
        syncIncludeChecks(m, present: present)
        includePopup.synchronizeTitleAndSelectedItem()
    }

    /// What is on, for the menu's title: "Folders, Photos, 2 other types".
    private func includeMenuTitle(_ all: [FileEntry]) -> String {
        let files = all.filter { !$0.isFolderLike }
        let folders = all.filter { $0.isFolderLike }.count
        let types = SheetInclude.typesPresent(files.map { $0.name })
        var on: [String] = []
        if folders > 0 && include.folders { on.append("Folders") }
        let ps = include.photosState(types.map { $0.ext })
        if ps == 1 { on.append("Photos") } else if ps == -1 { on.append("Some photos") }
        let others = types.filter { !SheetInclude.isPicture($0.ext) && include.shows(ext: $0.ext) }.count
        if others > 0 { on.append("\(others) other type\(others == 1 ? "" : "s")") }
        return on.isEmpty ? "Nothing" : on.joined(separator: ", ")
    }

    /// The checkboxes follow `include` (after a click, Photos also changes the picture types under it).
    private func syncIncludeChecks(_ m: NSMenu, present: [String]) {
        for item in m.items {
            guard let row = item.view as? IncludeCheckRow else { continue }
            switch row.kind {
            case .folders: row.state = include.folders ? .on : .off
            case .photos:
                let ps = include.photosState(present)
                row.state = ps == 1 ? .on : (ps == 0 ? .off : .mixed)
            case .type(let e): row.state = include.shows(ext: e) ? .on : .off
            }
        }
    }

    private func syncOpenIncludeMenu(_ all: [FileEntry]) {
        guard let m = includePopup.menu else { return }
        let present = SheetInclude.typesPresent(all.filter { !$0.isFolderLike }.map { $0.name }).map { $0.ext }
        if let first = m.items.first { first.title = includeMenuTitle(all) }
        syncIncludeChecks(m, present: present)
    }

    /// The menu closed: made again with the newest listing if anything changed while it was open.
    func includeMenuClosed() {
        if let all = includeMenuState.pending { rebuildIncludeMenu(all) }
    }

    @objc func includeToggleFolders(_ s: Any?) { include.folders = !include.folders; includeChanged() }
    @objc func includeTogglePhotos(_ s: Any?) {
        let present = SheetInclude.typesPresent(list.shownRootEntries.filter { !$0.isFolderLike }.map { $0.name }).map { $0.ext }
        include.setPhotos(include.photosState(present) != 1, present: present)
        includeChanged()
    }
    @objc func includeToggleType(_ s: Any?) {
        let e = (s as? NSMenuItem)?.representedObject as? String ?? (s as? IncludeCheckRow.Box)?.row?.typeExt
        if let e = e { include.toggle(e) }
        includeChanged()
    }
    @objc func includeAll(_ s: NSMenuItem) {
        include.folders = true
        for e in (s.representedObject as? [String]) ?? [] { include.overrides[e] = true }
        includeChanged()
    }
    @objc func includeReset(_ s: Any?) { include = SheetInclude(); includeChanged() }

    private func includeChanged() {
        App.log.info("Contact Sheet include: folders \(include.folders), \(include.overrides.filter { $0.value }.count) type(s) on, \(include.overrides.filter { !$0.value }.count) off")
        if includeMenuState.isOpen { syncOpenIncludeMenu(includeMenuState.lastAll) }
        refreshGrid()
    }

    /// Photography mode reads rating/label/camera/lens for the folder once (remembered per file).
    private func loadFactsIfNeeded(_ all: [FileEntry]) {
        let sig = list.resultsMode ? "results:\(all.count)" : "\(currentPath):\(all.count)"
        if sig == photoFactsFolder { return }
        photoFactsFolder = sig
        let unfinished = factsProgress.done < factsProgress.total
        if keepFactsOnReload { keepFactsOnReload = false } else { photoFacts = [:] }
        let photos = all.filter { $0.kind == .file && PhotoFormats.isImage($0.name) }
        factsProgress = (0, photos.count)
        factsBar.progress = photos.isEmpty ? nil : 0
        if photos.isEmpty {
            // alpha.174: nothing to read here - the folder left behind was read to its end all the same.
            if unfinished { PhotoFactsStore.shared.cancel() }
            return
        }
        PhotoFactsStore.shared.load(photos, onBatch: { [weak self] got, done, total in
            guard let s = self else { return }
            for (k, v) in got { s.photoFacts[k] = v }
            s.factsProgress = (done, total)
            s.factsBar.progress = total > 0 ? Double(done) / Double(total) : nil
            if s.photoFilter.needsFacts {
                s.refreshGrid()
            } else if s.photoBar.sortKey.needsFacts {
                // alpha.35: sorted by a detail - place the pictures as their details come in (at most twice a second).
                s.grid.facts = s.photoFacts
                s.refreshGridStatusOnly()
                if !s.sortRefreshPending {
                    s.sortRefreshPending = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak s] in
                        s?.sortRefreshPending = false
                        s?.refreshGrid()
                    }
                }
            } else {
                s.grid.facts = s.photoFacts
                s.grid.needsDisplay = true
                s.refreshGridStatusOnly()
            }
        }, onDone: { [weak self] in
            guard let s = self else { return }
            s.factsProgress = (s.factsProgress.total, s.factsProgress.total)
            s.factsBar.progress = nil
            s.refreshGrid()
        })
    }

    private func refreshGridStatusOnly() {
        photoBar.status.stringValue = factsProgress.done < factsProgress.total
            ? "Reading details \(factsProgress.done)/\(factsProgress.total)" : ""
    }

    /// Pictures the photo tools work on: the selection, or everything shown.
    private var photoTargets: [FileEntry] {
        let sel = list.selectedEntries().filter { $0.kind == .file && PhotoFormats.isImage($0.name) }
        if !sel.isEmpty { return sel }
        let source = viewMode == "list" ? list.shownRootEntries : grid.entries
        return source.filter { $0.kind == .file && PhotoFormats.isImage($0.name) }
    }

    // MARK: Compare

    @objc func compareSelected(_ sender: Any?) {
        let sel = list.selectedEntries().filter { $0.kind == .file && PhotoFormats.isImage($0.name) }
        if sel.count < 2 {
            showMessage("Select 2 to 4 pictures to compare", "Cmd-click or Shift-click pictures, then choose Compare.", style: .informational)
            return
        }
        CompareWindowController.show(Array(sel.prefix(4)))
    }

    // MARK: Contact sheet

    @objc func makeContactSheet(_ sender: Any?) {
        let pics = photoTargets
        if pics.isEmpty {
            showMessage("No pictures to put on a contact sheet", "Open a folder with pictures, or select some.", style: .informational)
            return
        }
        guard let opts = ContactSheetOptions.ask(count: pics.count, title: list.resultsMode ? "Search results" : Paths.lastComponent(currentPath)) else { return }
        let dir = list.resultsMode ? Paths.parent(pics[0].path) : currentPath
        let name = (opts.title.isEmpty ? "Contact Sheet" : opts.title + " Contact Sheet") + ".pdf"
        statusLabelText("Making contact sheet: 0 of \(ContactSheetLayout.plural(pics.count, "picture"))\u{2026}")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = ContactSheetMaker.render(pics, options: opts) { done in
                DispatchQueue.main.async { self?.statusLabelText("Making contact sheet: \(done) of \(pics.count)\u{2026}") }
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                guard let pdf = data else {
                    s.showMessage("The contact sheet could not be made", "Nothing was saved.")
                    s.updateStatus()
                    return
                }
                do {
                    let safeName = FileOperations.nameProblem(name) == nil ? name : "Contact Sheet.pdf"
                    let (saved, rec) = try App.ops.writeNewFile(pdf, in: dir, name: safeName)
                    s.registerUndo(rec)
                    s.refreshList(select: [saved])
                    App.log.info("Contact sheet saved: \(saved) (\(ContactSheetLayout.plural(pics.count, "picture")), \(pdf.count) bytes)")
                    let opened = ContactSheetMaker.openInAcrobat(saved)
                    s.statusLabelText("Contact sheet saved as \"\(Paths.lastComponent(saved))\" (\(Listing.sizeText(Int64(pdf.count))))" +
                                      (opened ? "" : " \u{2014} Acrobat not found, opened in the default PDF app"))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak s] in s?.updateStatus() }
                } catch {
                    s.showMessage("The contact sheet could not be saved", (error as? FileOpError)?.description ?? "\(error)")
                    s.updateStatus()
                }
            }
        }
    }
}

/// Small template icons for the view buttons (drawn, so they look right in both light and dark themes).
enum ViewIcons {
    static let list: NSImage = draw { r in
        for i in 0..<3 {
            let y = r.minY + 3 + CGFloat(i) * 4
            NSBezierPath(rect: NSRect(x: r.minX + 1, y: y, width: 2, height: 2)).fill()
            NSBezierPath(rect: NSRect(x: r.minX + 5, y: y, width: 10, height: 2)).fill()
        }
    }
    static let grid: NSImage = draw { r in
        for i in 0..<2 { for j in 0..<2 {
            NSBezierPath(rect: NSRect(x: r.minX + 2 + CGFloat(i) * 7, y: r.minY + 2 + CGFloat(j) * 6, width: 5, height: 4)).fill()
        } }
    }
    static let camera: NSImage = draw { r in
        let body = NSBezierPath(roundedRect: NSRect(x: r.minX + 1, y: r.minY + 2, width: 14, height: 9), xRadius: 1.5, yRadius: 1.5)
        body.append(NSBezierPath(rect: NSRect(x: r.minX + 5, y: r.minY + 11, width: 5, height: 2)))
        body.fill()
        let lens = NSBezierPath(ovalIn: NSRect(x: r.minX + 5, y: r.minY + 3.5, width: 6, height: 6))
        NSGraphicsContext.current?.compositingOperation = .clear
        lens.fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
    }

    /// alpha.100: Contact Sheet - a sheet of paper holding two rows of three small pictures.
    static let sheet: NSImage = draw { r in
        let page = NSBezierPath(rect: NSRect(x: r.minX + 1.5, y: r.minY + 0.5, width: 13, height: 13))
        page.lineWidth = 1
        page.stroke()
        for i in 0..<3 { for j in 0..<2 {
            NSBezierPath(rect: NSRect(x: r.minX + 3.5 + CGFloat(i) * 3.5, y: r.minY + 3 + CGFloat(j) * 4.5, width: 2.5, height: 3)).fill()
        } }
    }

    /// alpha.109 (user): New Folder - a little folder with a sparkle at its top right.
    static let newFolder: NSImage = draw { r in
        let f = NSBezierPath()
        // body with the tab on the left
        f.move(to: NSPoint(x: r.minX + 1, y: r.minY + 1.5))
        f.line(to: NSPoint(x: r.minX + 12.5, y: r.minY + 1.5))
        f.line(to: NSPoint(x: r.minX + 12.5, y: r.minY + 8.5))
        f.line(to: NSPoint(x: r.minX + 6.5, y: r.minY + 8.5))
        f.line(to: NSPoint(x: r.minX + 5.2, y: r.minY + 10))
        f.line(to: NSPoint(x: r.minX + 1, y: r.minY + 10))
        f.close()
        f.lineWidth = 1.2
        f.lineJoinStyle = .round
        f.stroke()
        // the sparkle: a small four-pointed star
        let c = NSPoint(x: r.maxX - 2.5, y: r.maxY - 2.8)
        let s = NSBezierPath()
        let big: CGFloat = 2.6, small: CGFloat = 0.7
        s.move(to: NSPoint(x: c.x, y: c.y + big))
        s.line(to: NSPoint(x: c.x + small, y: c.y + small))
        s.line(to: NSPoint(x: c.x + big, y: c.y))
        s.line(to: NSPoint(x: c.x + small, y: c.y - small))
        s.line(to: NSPoint(x: c.x, y: c.y - big))
        s.line(to: NSPoint(x: c.x - small, y: c.y - small))
        s.line(to: NSPoint(x: c.x - big, y: c.y))
        s.line(to: NSPoint(x: c.x - small, y: c.y + small))
        s.close()
        s.fill()
    }

    /// A box with a divider line through the middle that pokes out past the top and bottom.
    static let split: NSImage = draw { r in
        let box = NSBezierPath(rect: NSRect(x: r.minX + 1.5, y: r.minY + 2.5, width: 13, height: 9))
        box.lineWidth = 1.2
        box.stroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: r.midX, y: r.minY))
        line.line(to: NSPoint(x: r.midX, y: r.maxY))
        line.lineWidth = 1.4
        line.stroke()
    }

    /// A box with a horizontal divider that pokes out past the left and right edges (stacked panes).
    static let stack: NSImage = draw { r in
        let box = NSBezierPath(rect: NSRect(x: r.minX + 2.5, y: r.minY + 1.5, width: 11, height: 11))
        box.lineWidth = 1.2
        box.stroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: r.minX, y: r.midY))
        line.line(to: NSPoint(x: r.maxX, y: r.midY))
        line.lineWidth = 1.4
        line.stroke()
    }

    private static func draw(_ body: @escaping (NSRect) -> Void) -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 14), flipped: false) { r in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            body(r)
            return true
        }
        img.isTemplate = true
        return img
    }
}

/// A see-through frame drawn over another view (Photography Mode's blue outline). Never takes clicks.
final class OutlineOverlay: NSView {
    var lineWidth: CGFloat = 3

    override func draw(_ dirtyRect: NSRect) {
        let c = NSColor(srgbRed: 0.25, green: 0.55, blue: 0.95, alpha: 1)
        c.setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        path.lineWidth = lineWidth
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
}


// MARK: - Ratings and metadata (Photography mode)

extension BrowserPane {
    /// The selected pictures (writing always needs an explicit selection - never "everything shown").
    /// PhotoLab: the selected pictures, one per set row (the editor's pictures; writes add the members).
    var selectedPicturePaths: [String] {
        return list.selectedRowEntries().filter { $0.kind == .file && PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }.map { $0.path }
    }

    /// PhotoLab: select the next / previous picture in the order shown (the editor's Prev / Next).
    @discardableResult
    func stepPicture(_ delta: Int) -> Bool {
        let order: [FileEntry]
        if viewMode == "list" {
            order = (0..<list.table.numberOfRows).compactMap { (list.table.item(atRow: $0) as? FileNode)?.entry }
        } else {
            order = grid.entries
        }
        let pics = order.filter { $0.kind == .file && PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }
        guard !pics.isEmpty else { return false }
        let cur = viewMode == "list" ? list.selectedRowEntries().first?.path : grid.selectedPaths.first
        let i = cur.flatMap { c in pics.firstIndex { $0.path == c } } ?? (delta > 0 ? -1 : pics.count)
        let n = i + delta
        guard n >= 0 && n < pics.count else { return false }
        selectSinglePicture(pics[n].path)
        return true
    }

    /// PhotoLab: only this picture selected (list and thumbnails), scrolled into view.
    func selectSinglePicture(_ p: String) {
        if viewMode != "list" { grid.setSelection(paths: [p]) }
        syncingSelection = true
        list.select(paths: [p], scroll: true)
        syncingSelection = false
    }

    var selectedPictures: [FileEntry] {
        return list.selectedEntries().filter { $0.kind == .file && PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }
    }

    /// alpha.73 (user, as Photo Mechanic): Cmd-[ / Cmd-] in the Contact Sheet, or the right-click menu - the
    /// selected pictures are turned a quarter left / right: their orientation is written (EXIF inside JPEG /
    /// TIFF, XMP in RAW sidecars and inside RAWs, as Settings say), never their pixels. Undo turns them back.
    func rotateSelected(_ turns: Int) {
        guard viewMode == "photo" else { NSSound.beep(); return }
        let pics = selectedPictures.filter { !VirtualPlaces.isVirtual($0.path) }
        if pics.isEmpty {
            NSSound.beep()
            photoBar.status.stringValue = "Select the pictures to rotate first"
            return
        }
        var c = MetaChange()
        c.rotate = turns
        App.log.info("ROTATE \(turns < 0 ? "left" : "right"): \(pics.count) picture(s)")
        applyMetadata(pics.map { $0.path }, c, title: turns < 0 ? "Rotate Left" : "Rotate Right")
    }
    @objc func rotateLeft(_ sender: Any?) { rotateSelected(-1) }
    @objc func rotateRight(_ sender: Any?) { rotateSelected(1) }

    /// Keys 0-5 / the Rate menu: star rating for the selected pictures.
    func rateSelected(_ n: Int) {
        let pics = selectedPictures
        if pics.isEmpty {
            NSSound.beep()
            photoBar.status.stringValue = "Select the pictures to rate first"
            return
        }
        var c = MetaChange()
        c.rating = n
        // The stars show at once; the write (with its checks) runs in the background.
        for p in pics {
            var f = photoFacts[p.path] ?? PhotoFacts()
            f.rating = n
            photoFacts[p.path] = f
        }
        grid.facts = photoFacts
        grid.needsDisplay = true
        FastPreview.shared.refreshCaption()
        applyMetadata(pics.map { $0.path }, c, title: n == 0 ? "Remove rating" : "Rate " + String(repeating: "\u{2605}", count: n), background: true)
    }

    /// Cmd-0..8 / the Rate menu: Photo Mechanic colour class for the selected pictures (0.14).
    func colorClassSelected(_ n: Int) {
        let pics = selectedPictures
        if pics.isEmpty {
            NSSound.beep()
            photoBar.status.stringValue = "Select the pictures first"
            return
        }
        var c = MetaChange()
        c.colorClass = n
        for p in pics {
            var f = photoFacts[p.path] ?? PhotoFacts()
            f.colorClass = n == 0 ? nil : n
            photoFacts[p.path] = f
        }
        grid.facts = photoFacts
        grid.needsDisplay = true
        FastPreview.shared.refreshCaption()
        applyMetadata(pics.map { $0.path }, c, title: n == 0 ? "Remove colour class" : "Colour class \(n) \(Prefs.colorClassNames[n - 1])", background: true)
    }

    @objc func editMetadata(_ sender: Any?) {
        // alpha.139: in Elvis, the Elvis Tools panel with Metadata (Elvis's fields, not the file's)
        if ElvisCatalog.isElvis(currentPath) { ElvisTools.open("metadata", for: self); return }
        let pics = selectedPictures
        if pics.isEmpty {
            NSSound.beep()
            photoBar.status.stringValue = "Select the pictures to edit first"
            return
        }
        // PhotoLab: PhotoLab 1's editor (follows the selection, carry fields, smart field, Apply+Next).
        if Prefs.photoLabMetaEditor {
            MetaEditWindow.show(for: self)
            return
        }
        metadataEditor?.close()
        let paths = pics.map { $0.path }
        let w = MetadataEditorWindow(mode: .selection, paths: paths, pathsNow: { paths }) { [weak self] targets, change, done in
            guard let s = self else { return }
            s.applyMetadata(targets, change, title: "Edit metadata", done: done)
        }
        metadataEditor = w
        w.showWindow(nil)
    }

    /// 0.18.15: the Metadata Template (Cmd-I): one window for the whole app, kept filled in; Apply writes
    /// to the pictures selected at that moment in the pane that opened it last.
    @objc func metadataTemplate(_ sender: Any?) {
        let w = MetadataEditorWindow.template ?? MetadataEditorWindow(mode: .template, paths: [], pathsNow: { [] }) { _, _, _ in }
        MetadataEditorWindow.template = w
        w.pathsNow = { [weak self] in self?.selectedPictures.map { $0.path } ?? [] }
        w.applyTo = { [weak self] targets, change, done in
            guard let s = self else { done(BatchReport()); return }
            s.applyMetadata(targets, change, title: "Metadata template", done: done)
        }
        w.applyItems = { [weak self] items, done in
            guard let s = self else { done(BatchReport()); return }
            s.applyMetadataPerPicture(items, title: "Metadata template", done: done)
        }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    /// Write a change (FileOperations.writeMetadata: copy, write the copy, verify, swap) and show the result.
    func applyMetadata(_ paths: [String], _ c: MetaChange, title: String, background: Bool = false, done: ((BatchReport) -> Void)? = nil) {
        let all = metadataFamily(paths)
        if background && App.ops.metadataTool != nil {
            // PhotoLab: every picture waiting for this write shows a spinner until it is done.
            MetaPending.shared.add(all)
            BackgroundMetaWriter.shared.enqueue(all.map { (image: $0, change: c) }, title: title, pane: self)
            return
        }
        applyMetadata(items: all.map { (image: $0, change: c) }, title: title, done: done)
    }

    /// The pictures a metadata change to `paths` goes to. alpha.131: a view that combines - the whole
    /// groups (a List set row's pictures, a Contact Sheet tile's RAW, JPG and HEIC); a view that separates -
    /// exactly these (a RAW's sidecar is always written with it, by the writer).
    func metadataFamily(_ paths: [String]) -> [String] {
        guard combinesGroups else { return paths }
        var all = paths
        var seen = Set(paths)
        if list.groupSets {
            for p in paths {
                for m in list.setMembers(of: p) where !PhotoFormats.isSidecar(m.name) && PhotoFormats.isImage(m.name) && !seen.contains(m.path) {
                    seen.insert(m.path)
                    all.append(m.path)
                }
            }
        }
        for p in picturesOfGroups(paths) where !seen.contains(p) {
            seen.insert(p)
            all.append(p)
        }
        return all
    }

    /// PhotoLab P19: a different change per picture (template tokens, append / prepend), each picture's
    /// group getting its change when the view combines. background: the background writer (ring, Undo).
    func applyMetadataPerPicture(_ items: [(image: String, change: MetaChange)], title: String, background: Bool = false,
                                 done: ((BatchReport) -> Void)? = nil) {
        var all: [(image: String, change: MetaChange)] = []
        var seen = Set<String>()
        for it in items {
            for p in metadataFamily([it.image]) where !seen.contains(p) {
                seen.insert(p)
                all.append((image: p, change: it.change))
            }
        }
        if background && App.ops.metadataTool != nil {
            MetaPending.shared.add(all.map { $0.image })
            BackgroundMetaWriter.shared.enqueue(all, title: title, pane: self)
            return
        }
        applyMetadata(items: all, title: title, done: done)
    }

    /// 0.18: a different change per picture (Find & Replace).
    /// 0.18.7: with a small one-bar progress sheet (QuickProgress) that appears and disappears at once.
    /// A window pops up afterwards only when something failed or needs your attention; skipped files
    /// and routine notes are in Find's log.
    /// `registerUndo` false: the caller combines the Undo with its own (Find and Replace in names + metadata).
    func applyMetadata(items: [(image: String, change: MetaChange)], title: String, progress: ((Int, Int) -> Void)? = nil,
                       registerUndo: Bool = true, done: ((BatchReport) -> Void)? = nil) {
        guard App.ops.metadataTool != nil else {
            showMessage("ExifTool is not available", "Ratings and metadata are written with the ExifTool inside PhotoLab.app, which could not be started (Help > Run Photo Self-Test shows why). Nothing was written.")
            keepFactsOnReload = false
            photoFactsFolder = ""
            refreshGrid()
            return
        }
        let count = items.count
        // 0.18.7: a small sheet with one bar, at once; it goes away the moment the work ends.
        // alpha.165 (user): the bigger batches (template, Find and Replace, editor) list the files being written.
        let qp = QuickProgress(title: title == "Rating" || title == "Colour class" ? "Writing" : title, total: count, parent: view.window,
                               showsFiles: count > 1)
        qp.show()
        let started = Date()
        // alpha.125 (user): while the progress sheet is up, the panes leave these folders alone (no re-reading
        // after each file, no details or thumbnails read again); they are read once when the writing is done.
        let busy = Array(Set(items.map { Paths.parent($0.image) }))
        BusyFolders.begin(busy)
        // The one metadata queue: waits for background writes still running (never two on one file).
        BackgroundMetaWriter.shared.queue.async { [weak self] in
            let r = App.ops.writeMetadata(items, progress: { n, total in
                qp.set(done: n, total: total)
                if let p = progress { DispatchQueue.main.async { p(n, total) } }
            }, isCancelled: { qp.isCancelled }, working: { w, files in qp.setWorking(worker: w, files: files) })
            DispatchQueue.main.async {
                let held = BusyFolders.end(busy)
                if held > 0 { App.log.info("\(title): \(held) folder reload(s) / detail read(s) waited for the writing") }
                qp.close()
                App.log.info(String(format: "\(title): \(r.done.count) file(s) written and checked in %.1f s", Date().timeIntervalSince(started)))
                for n in r.skipped { App.log.info("Skipped: " + n) }
                for n in r.notes { App.log.info("Note: " + n) }
                self?.metadataWritten(r, title: title, registerUndo: registerUndo, done: done)
            }
        }
    }

    /// 0.18.10: a background write (ratings, colour classes) has finished.
    func backgroundWriteFinished(_ r: BatchReport, title: String, owner: Bool, stillWriting: Int) {
        if owner, let u = r.undo { registerUndo(u) }
        photoBar.status.stringValue = stillWriting > 0 ? "Writing \(stillWriting) in the background\u{2026}"
            : (r.failed.isEmpty ? "\(title): \(r.done.count) written and checked" : "\(title): \(r.failed.count) failed")
        if stillWriting > 0 && r.failed.isEmpty { return }      // the stars already show; read again at the end
        if r.unchanged.count > 0 && r.done.isEmpty && r.failed.isEmpty {
            photoBar.status.stringValue = "\(title): already so - nothing written"
        }
        refreshFacts(afterWriting: r)
        updateInspector()
        if owner && (!r.failed.isEmpty || r.notes.contains { $0.contains("hidden") || $0.contains("could not") }) { showReport(title, r) }
    }

    /// alpha.51 (user): after a write only the pictures written (and those whose write failed) have their
    /// details read again - before, the whole folder's were checked again (a sidecar look per picture on
    /// the share) after every star or colour.
    func refreshFacts(afterWriting r: BatchReport) {
        refreshFacts(files: r.done.map { $0.to } + r.done.map { $0.from } + r.failed.map { $0.path })
    }

    /// alpha.57: the same for pictures written outside this pane (a plugin, a face tool).
    func refreshFacts(files: [String]) {
        guard !files.isEmpty else { return }
        InspectorController.clearMemory()
        let known = { (n: String) in PhotoFormats.isImage(n) || PhotoFormats.isSidecar(n) }
        // A sidecar written stands for the pictures of its name.
        var bases = Set<String>(), direct = Set<String>()
        for f in files where !f.isEmpty {
            if PhotoFormats.isSidecar(Paths.lastComponent(f)) {
                bases.insert(Paths.join(Paths.parent(f), FaceWalk.baseName(Paths.lastComponent(f), known: known)).lowercased())
            } else {
                direct.insert(f)
            }
        }
        var want: [FileEntry] = []
        for e in list.rootEntries where e.kind == .file && PhotoFormats.isImage(e.name) && !PhotoFormats.isSidecar(e.name) {
            let b = Paths.join(Paths.parent(e.path), FaceWalk.baseName(e.name, known: known)).lowercased()
            if direct.contains(e.path) || bases.contains(b) { want.append(e) }
        }
        guard !want.isEmpty else { refreshGrid(); return }
        PhotoFactsStore.shared.forget(want.map { $0.path })
        PhotoFactsStore.shared.load(want, separate: true, onBatch: { [weak self] got, _, _ in
            guard let s = self else { return }
            for (k, v) in got { s.photoFacts[k] = v }
        }, onDone: { [weak self] in
            guard let s = self else { return }
            s.grid.facts = s.photoFacts
            if s.photoFilter.needsFacts || s.photoBar.sortKey.needsFacts { s.refreshGrid() } else { s.grid.needsDisplay = true }
            FastPreview.shared.refreshCaption()
        })
    }

    /// After a metadata write: Undo, the pictures' details read again, a report only if something failed.
    func metadataWritten(_ r: BatchReport, title: String, registerUndo: Bool, done: ((BatchReport) -> Void)?) {
        do {
            let s = self
            // 0.18.14: the steps after a write are marked, so a beachball names the right one.
            StallWatch.mark("after writing metadata: Undo for \(r.done.count) files")
            if registerUndo, let u = r.undo { s.registerUndo(u) }
            PhotoFactsStore.shared.forget(r.done.flatMap { [$0.from, $0.to] } + r.failed.map { $0.path })
            var st = "\(title): \(r.done.count) written and checked"
            if !r.skipped.isEmpty { st += ", \(r.skipped.count) skipped" }
            if r.cancelled { st += " (stopped)" }
            if !r.unchanged.isEmpty { st += ", \(r.unchanged.count) already so" }
            s.photoBar.status.stringValue = r.failed.isEmpty ? st : "\(title): \(r.failed.count) failed"
            // alpha.51: the details of the pictures written are read again - not the whole folder's.
            StallWatch.mark("after writing metadata: refreshing the thumbnails")
            s.refreshFacts(afterWriting: r)
            StallWatch.mark("after writing metadata: Info panel (\(s.selection.count) selected)")
            s.updateInspector()
            let attention = !r.failed.isEmpty || r.notes.contains { $0.contains("hidden") || $0.contains("could not") }
            StallWatch.mark("after writing metadata: report window")
            if attention { s.showReport(title, r) }
            done?(r)
            StallWatch.mark("(idle) after writing metadata")
        }
    }
}


// MARK: - Include subfolders (0.16)

extension BrowserPane {
    /// Photography mode: show every picture in this folder and all folders inside it, in one grid.
    /// Stays on while you move between folders in Photography mode; off when you leave the mode.
    /// PhotoLab: a contact sheet opened "recursively" shows every picture under the folder in one sheet
    /// (Include subfolders); a plain one doesn't. `folderShown`: the folder is already on screen.
    func setContactSheetRecursive(_ on: Bool, folderShown: Bool) {
        if on == subfoldersOn { return }
        if folderShown && !list.loading { setIncludeSubfolders(on); return }
        subfoldersOn = on   // applied when the folder has loaded (recursiveAfterLoad)
        photoBar.setSubfolders(on)
        if !on { stopRecursive(reload: false) }
    }

    func setIncludeSubfolders(_ on: Bool) {
        subfoldersOn = on
        if isContactSheet && active < tabs.count { tabs[active].recursive = on }   // alpha.80: per tab
        photoBar.setSubfolders(on)
        if on {
            startRecursive()
        } else {
            stopRecursive(reload: true)
        }
    }

    /// alpha.88: items dropped on "Open in Contact Sheet": each folder in a tab; files: their folder, the
    /// files selected (looked at off the main thread - they may be on a share).
    func openDropped(_ paths: [String]) {
        let list = Array(paths.prefix(20))
        if list.isEmpty { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var folders: [String] = []
            var files: [String: [String]] = [:]
            var order: [String] = []
            for p in list {
                var e: Int32 = 0
                guard let st = Sys.statInfo(p, &e) else { continue }
                if st.isDirectory && !ComboPlaces.isPackage(Paths.lastComponent(p)) {
                    folders.append(p)
                } else {
                    let parent = Paths.parent(p)
                    if files[parent] == nil { order.append(parent) }
                    files[parent, default: []].append(Paths.lastComponent(p))
                }
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                for f in folders { s.comboOpen(f, recursive: false) }
                for parent in order { s.comboOpen(parent, recursive: false, select: files[parent] ?? []) }
                s.window?.makeFirstResponder(s.grid)
                App.log.info("Dropped: \(folders.count) folder(s), \(order.count) folder(s) of files opened in the contact sheet")
            }
        }
    }

    /// After a folder has loaded (or the view mode changed): show its whole tree if asked for.
    func recursiveAfterLoad() {
        // alpha.81: a Subfolders tab came back: its tree's pictures as they were, nothing read.
        if let r = pendingRecursiveRestore {
            pendingRecursiveRestore = nil
            if subfoldersOn && viewMode == "photo" && recursiveRoot == nil && !list.loading {
                recursiveToken += 1
                recursiveRoot = currentPath
                lastSummary = nil
                list.beginResults()
                list.appendResults(r.entries)
                list.endResults()
                searchStatus = r.status
                recursiveFolders = r.folders
                startRecursiveWatch()
                overlay.isHidden = true        // the root's own (empty) listing said "empty"
                photoFacts = r.facts
                photoFactsFolder = r.sig
                refreshGrid()
                updateStatus()
                App.log.info("Include subfolders: \(r.entries.count) pictures shown from the tab's memory (Cmd-R reads the folders again)")
                return
            }
        }
        let elvisFolder = list.virtualFolder && ElvisCatalog.isElvis(currentPath)      // alpha.154
        if subfoldersOn && viewMode == "photo" && (!list.resultsMode || elvisFolder) && recursiveRoot == nil && !list.loading {
            startRecursive()
        }
    }

    func startRecursive() {
        guard viewMode == "photo" else { return }
        if ElvisCatalog.isElvis(currentPath) { startElvisSubfolders(); return }    // alpha.136: one Elvis query, paged
        let root = currentPath
        endSearchUI(reload: false)
        recursiveToken += 1
        let token = recursiveToken
        recursiveRoot = root
        lastSummary = nil
        list.beginResults()
        searchStatus = "Including subfolders: reading\u{2026}"
        updateStatus()
        refreshGrid()
        recursiveFolders = []
        stopRecursiveWatch()
        let hidden = Prefs.showHidden
        App.log.info("Include subfolders: \(root)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sum = PhotoTree.collect(root, includeHidden: hidden,
                                        isPackage: { p, ext in KindCache.shared.isPackage(path: p, ext: ext) },
                                        isCancelled: { [weak self] in self.map { $0.recursiveToken != token } ?? true },
                                        batch: { got in
                                            DispatchQueue.main.async {
                                                guard let s = self, s.recursiveToken == token else { return }
                                                s.list.appendResults(got)
                                                s.refreshGrid()
                                            }
                                        })
            DispatchQueue.main.async {
                guard let s = self, s.recursiveToken == token else { return }
                s.list.endResults()
                s.recursiveFolders = sum.cancelled ? [] : sum.folderPaths
                var t = "\(sum.pictures) picture\(sum.pictures == 1 ? "" : "s") in \(sum.folders) folder\(sum.folders == 1 ? "" : "s") (subfolders included)"
                if sum.limited { t += " - first \(PhotoTree.maxPictures) only" }
                if !sum.problems.isEmpty { t += " - \(sum.problems.count) folder\(sum.problems.count == 1 ? "" : "s") could not be read" }
                s.searchStatus = t
                if !sum.cancelled { s.startRecursiveWatch() }
                App.log.info("Include subfolders: \(t)")
                for p in sum.problems.prefix(20) { App.log.warn("Include subfolders: not read \(p.path) - \(p.reason) (code \(p.code))") }
                s.refreshGrid()
                s.updateStatus()
            }
        }
    }

    func stopRecursive(reload: Bool) {
        stopRecursiveWatch()
        let was = recursiveRoot != nil
        recursiveToken += 1
        recursiveRoot = nil
        grid.folderRoot = nil
        if was && reload {
            list.load(currentPath, selectPaths: [], showHidden: Prefs.showHidden)
            updateTitle()
        }
    }

    // MARK: alpha.89 - the shown Subfolders view watches its tree

    /// Most folders a shown Subfolders view watches (beyond it: "Refresh to update").
    static let maxRecursiveWatch = 300

    func stopRecursiveWatch() {
        if let w = recursiveWatch { w.queue.async { w.cancelAll() } }
        recursiveWatch = nil
        recursiveChanged.removeAll()
        if !recursiveWatchNote.isEmpty, searchStatus.hasSuffix(recursiveWatchNote) {
            searchStatus = String(searchStatus.dropLast(recursiveWatchNote.count))
        }
        recursiveWatchNote = ""
    }

    /// Every folder of the tree shown is watched (on a share the server reports changes; nothing polled).
    /// If any folder can't be watched (too many, or the watch limit), none is: the view says "Refresh to
    /// update" rather than showing some changes and missing others.
    func startRecursiveWatch() {
        stopRecursiveWatch()
        guard recursiveRoot != nil, !recursiveFolders.isEmpty else { return }
        let token = recursiveToken
        if recursiveFolders.count > BrowserPane.maxRecursiveWatch {
            noteRecursiveUnwatched()
            return
        }
        let ws = FolderWatchSet(limit: BrowserPane.maxRecursiveWatch) { [weak self] f in
            DispatchQueue.main.async { self?.recursiveFolderReported(f, token: token) }
        }
        recursiveWatch = ws
        ws.addLater(recursiveFolders) { [weak self] failed in
            if failed.isEmpty { return }
            DispatchQueue.main.async {
                guard let s = self, s.recursiveToken == token, s.recursiveWatch === ws else { return }
                App.log.info("W-WATCH-2 Subfolders view not watched: \(failed.count) of \(s.recursiveFolders.count) folders over the watch limit")
                s.stopRecursiveWatch()
                s.noteRecursiveUnwatched()
            }
        }
    }

    private func noteRecursiveUnwatched() {
        recursiveWatchNote = " - not watched (too many folders): Refresh to update"
        searchStatus += recursiveWatchNote
        updateStatus()
    }

    /// Reports collected for 0.3 s, then the folders read again (held while a copy of ours works there).
    private func recursiveFolderReported(_ folder: String, token: Int) {
        guard recursiveToken == token, recursiveWatch != nil else { return }
        let first = recursiveChanged.isEmpty
        recursiveChanged.insert(folder)
        if !first { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let s = self, s.recursiveToken == token, s.recursiveWatch != nil else { return }
            if s.recursiveChanged.contains(where: { BusyFolders.isBusy($0, holding: true) }) {
                let held = s.recursiveChanged
                s.recursiveChanged.removeAll()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { for f in held { s.recursiveFolderReported(f, token: token) } }
                return
            }
            let dirs = s.recursiveChanged
            s.recursiveChanged.removeAll()
            s.relistRecursive(dirs, token: token)
        }
    }

    /// Each reported folder listed again: its pictures replace the ones shown; new subfolders are read
    /// (and watched), gone ones leave the view.
    private func relistRecursive(_ dirs: Set<String>, token: Int) {
        let known = Set(recursiveFolders)
        let hidden = Prefs.showHidden
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let cancelled: () -> Bool = { [weak self] in self.map { $0.recursiveToken != token } ?? true }
            var replace: [String: [FileEntry]] = [:]
            var gone: [String] = []
            var added: [FileEntry] = []
            var newFolders: [String] = []
            for d in dirs.sorted() where known.contains(d) {
                if cancelled() { return }
                let r = DirectoryReader.read(d, includeHidden: hidden, isCancelled: cancelled)
                if r.cancelled { return }
                if r.folderError != nil { gone.append(d); continue }
                var pics: [FileEntry] = []
                var subs = Set<String>()
                for e in r.entries {
                    if e.kind == .directory {
                        if !KindCache.shared.isPackage(path: e.path, ext: e.ext) { subs.insert(e.path) }
                        continue
                    }
                    guard e.kind == .file else { continue }
                    if PhotoFormats.isImage(e.name) || PhotoFormats.isSidecar(e.name) { pics.append(e) }
                }
                replace[d] = pics
                let kids = Set(known.filter { Paths.parent($0) == d })
                gone += kids.subtracting(subs).sorted()
                for sub in subs.subtracting(kids).sorted() {
                    let sum = PhotoTree.collect(sub, includeHidden: hidden,
                                                isPackage: { p, ext in KindCache.shared.isPackage(path: p, ext: ext) },
                                                isCancelled: cancelled, batch: { added += $0 })
                    if sum.cancelled { return }
                    newFolders += sum.folderPaths
                }
            }
            DispatchQueue.main.async {
                guard let s = self, s.recursiveToken == token, let ws = s.recursiveWatch else { return }
                if replace.isEmpty && gone.isEmpty { return }
                s.list.updateFolderResults(replace: replace, gone: gone, added: added)
                let isGone: (String) -> Bool = { f in gone.contains(where: { f == $0 || Paths.isInside(f, root: $0) }) }
                let goneFolders = s.recursiveFolders.filter(isGone)
                s.recursiveFolders = s.recursiveFolders.filter { !isGone($0) } + newFolders
                if !goneFolders.isEmpty { ws.queue.async { for f in goneFolders { ws.remove(f) } } }
                if !newFolders.isEmpty {
                    if s.recursiveFolders.count > BrowserPane.maxRecursiveWatch {
                        s.stopRecursiveWatch()
                        s.noteRecursiveUnwatched()
                    } else {
                        ws.addLater(newFolders) { failed in
                            if failed.isEmpty { return }
                            DispatchQueue.main.async {
                                guard s.recursiveToken == token, s.recursiveWatch === ws else { return }
                                s.stopRecursiveWatch()
                                s.noteRecursiveUnwatched()
                            }
                        }
                    }
                }
                let pictures = s.list.rootEntries.filter { PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }.count
                let note = s.recursiveWatchNote
                s.searchStatus = "\(pictures) picture\(pictures == 1 ? "" : "s") in \(s.recursiveFolders.count) folder\(s.recursiveFolders.count == 1 ? "" : "s") (subfolders included)" + note
                App.log.info("Subfolders view: \(replace.count) folder(s) read again after a change notice, \(newFolders.count) new, \(goneFolders.count) gone")
                s.refreshGrid()
                s.updateStatus()
            }
        }
    }
}

// MARK: - The Include menu stays open (alpha.122, user)

/// Whether a pane's Include menu is open, and the listing it should be made from when it closes.
final class IncludeMenuState: NSObject, NSMenuDelegate {
    enum Kind { case folders, photos, type(String) }
    weak var pane: BrowserPane?
    private(set) var isOpen = false
    var pending: [FileEntry]?
    var lastAll: [FileEntry] = []

    func menuWillOpen(_ menu: NSMenu) { isOpen = true }

    func menuDidClose(_ menu: NSMenu) {
        isOpen = false
        // after the menu's own tracking has ended
        DispatchQueue.main.async { [weak self] in self?.pane?.includeMenuClosed() }
    }
}

/// One tick of the Include menu as a checkbox inside the menu item: a click changes it without closing
/// the menu (an ordinary menu item always closes its menu). Esc or a click outside the menu closes it.
final class IncludeCheckRow: NSView {
    final class Box: NSButton {
        weak var row: IncludeCheckRow?
    }

    let kind: IncludeMenuState.Kind
    private let box: Box

    var typeExt: String? {
        if case .type(let e) = kind { return e }
        return nil
    }

    var state: NSControl.StateValue {
        get { return box.state }
        set { box.state = newValue }
    }

    init(title: String, kind: IncludeMenuState.Kind, indent: Int, target: AnyObject, action: Selector) {
        self.kind = kind
        let b = Box(checkboxWithTitle: title, target: target, action: action)
        b.font = NSFont.menuFont(ofSize: 0)
        if case .photos = kind { b.allowsMixedState = true }
        b.sizeToFit()
        box = b
        let left: CGFloat = 14 + CGFloat(indent) * 14
        super.init(frame: NSRect(x: 0, y: 0, width: left + b.frame.width + 24, height: 22))
        box.row = self
        box.frame.origin = NSPoint(x: left, y: (22 - box.frame.height) / 2)
        addSubview(box)
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }
}
