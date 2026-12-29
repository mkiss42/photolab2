// FileCommands.swift
// Menu and context-menu commands for a browser window. All changes go through App.ops (FileOperations).

import AppKit
import CoreServices

extension BrowserPane {

    // MARK: Helpers

    /// The selected local items. An FTP pane has none (its hidden local list is never acted on).
    var selection: [FileEntry] { return isFTP ? [] : list.selectedEntries() }

    /// Where new items go: the folder holding the selection (it may be an expanded subfolder), else the current folder.
    var targetFolder: String {
        if list.resultsMode { return currentPath }
        if let first = selection.first { return Paths.parent(first.path) }
        return currentPath
    }

    /// True when a text field is being edited: file commands then leave the keyboard to the text field.
    private var editingText: NSTextView? {
        return window?.firstResponder as? NSTextView
    }

    func registerUndo(_ record: UndoRecord) {
        let name = record.actionName
        let h = UndoHistory.shared.add(record)       // alpha.142: also in Edit > Undo History
        undoStack.registerUndo(withTarget: self) { target in
            target.performUndo(record, name: name, history: h.id, generation: h.generation)
        }
        undoStack.setActionName(name)
    }

    private func performUndo(_ record: UndoRecord, name: String, history: Int, generation: Int) {
        // alpha.142: undone (or redone) from the Undo History meanwhile - not again here
        if !UndoHistory.shared.isCurrent(history, generation: generation) {
            showMessage("\(name) was already undone or redone", "It was done from Edit > Undo History. Nothing was changed.")
            return
        }
        if case .metadata(let items) = record { PhotoFactsStore.shared.forget(items.map { $0.image }) }
        do {
            let redo = try App.ops.undo(record)
            let g = UndoHistory.shared.flipped(history, next: redo)
            if let r = redo {
                undoStack.registerUndo(withTarget: self) { target in
                    target.performUndo(r, name: name, history: history, generation: g)
                }
                undoStack.setActionName(name)
            }
        } catch {
            App.log.warn("Undo \(name) failed: \(error)")
            showMessage("\(name) could not be undone", "\(error)")
        }
        refreshList(select: [])
    }

    /// Reload the list (keeps expanded folders) and select these full paths.
    /// alpha.67: after a rename - the contact sheet shows the new names (and keeps the pictures) at once,
    /// only for the renamed items; then the folder is read again as before.
    func afterRename(_ pairs: [(from: String, to: String)], select: [String]) {
        // alpha.73 (user: the details under renamed thumbnails still needed a refresh): the contact sheet's
        // own copy of the details is keyed by path and is not read again for a rename (same folder, same
        // count), so it follows the new names here.
        for p in pairs { if let f = photoFacts[p.from] { photoFacts[p.to] = f } }
        grid.renamed(pairs)
        refreshList(select: select)
    }

    func refreshList(select paths: [String]) {
        if list.resultsMode { return }
        // 0.17: a reload while a name is typed in place would cover the field (new rows are drawn over
        // it - the "typing not shown" after New Folder). Wait until the name is done.
        if inlineEditor != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refreshList(select: paths) }
            return
        }
        // alpha.28 (user): select the moved/copied items only where they show already - a closed
        // folder they went into stays closed.
        list.load(currentPath, selectPaths: list.shownWithoutOpening(paths), showHidden: Prefs.showHidden)
    }

    func showFailure(_ title: String, _ error: Error) {
        let text = (error as? FileOpError)?.description ?? "\(error)"
        App.log.warn("\(title): \(text)")
        showMessage(title, text)
    }

    /// Show a batch result if anything went wrong or needs mentioning.
    func showReport(_ title: String, _ r: BatchReport) {
        for l in r.summaryLines { App.log.info("\(title): \(l)") }
        if r.failed.isEmpty && r.notes.isEmpty && !r.cancelled { return }
        // alpha.81 (user): items that are gone mean the folder changed since it was shown (the tab kept its
        // listing, or someone else moved them): say so, and offer to read it again.
        let gone = r.failed.filter { f in
            switch f.error {
            case .notFound: return true
            case .system(_, let code, _): return code == ENOENT
            default: return false
            }
        }
        if !gone.isEmpty {
            App.log.warn("W-STALE-1 \(gone.count) item(s) gone since the folder was shown (\(title))")
            let a = ThemedAlert()
            a.messageText = "This folder changed since it was shown"
            var info = "\(gone.count == 1 ? "1 item is" : "\(gone.count) items are") no longer where PhotoLab shows \(gone.count == 1 ? "it" : "them") (moved, renamed or removed elsewhere). Nothing was changed for \(gone.count == 1 ? "it" : "them")."
            if gone.count < r.failed.count || !r.notes.isEmpty { info += "\n\n" + r.dialogSummary }
            a.informativeText = info
            a.addButton(withTitle: "Refresh")
            a.addButton(withTitle: "OK")
            if a.runModal() == .alertFirstButtonReturn { refresh(nil) }
            return
        }
        // alpha.122 (user): nothing failed (a replace, a copy or move with notes, or stopped early): no dialog to
        // click away - a toast that goes by itself. Only failures (something was not done) still ask for OK.
        if r.failed.isEmpty {
            showNotice(title, r.dialogSummary, important: !r.notes.isEmpty)
            return
        }
        // alpha.40 (user): a summary, not the whole list (the dialog grew past the screen; the full list is in the log).
        showMessage(title, r.dialogSummary, style: .warning)
    }

    /// alpha.122 (user): a report of something finished, without a dialog (NoticeToast).
    func showNotice(_ title: String, _ info: String, important: Bool = false) {
        App.log.info("Notice: \(title)")
        NoticeToast.shared.show(title, info, in: view.window, important: important)
    }

    /// Ask for a name. Returns nil if cancelled.
    func promptName(title: String, info: String, initial: String, button: String) -> String? {
        let a = ThemedAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = initial
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingMiddle
        a.accessoryView = field
        a.window.initialFirstResponder = field
        // Select the name without its extension, like Finder.
        let baseLen = Paths.baseName(initial).utf16.count
        DispatchQueue.main.async {
            if let ed = field.currentEditor() {
                ed.selectedRange = NSRange(location: 0, length: baseLen)
            }
        }
        let resp = a.runModal()
        if resp != .alertFirstButtonReturn { return nil }
        return field.stringValue
    }

    private func isPlainFolder(_ e: FileEntry) -> Bool {
        return e.isFolderLike && e.ext != "app" && !KindCache.shared.isPackage(e)
    }

    private func isPackageLike(_ e: FileEntry) -> Bool {
        return e.kind == .directory && (e.ext == "app" || KindCache.shared.isPackage(e))
    }

    // MARK: Open

    @objc func openSelected(_ sender: Any?) {
        if let tv = editingText {
            tv.moveToEndOfDocument(nil)
            return
        }
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        open(sel)
    }

    /// 0.17.7: Cmd held while clicking (a double-click on a folder, a sidebar item, a path bar part) opens
    /// that folder in a new window, as in Finder. Only for mouse clicks: Cmd-Down / Cmd-O stay "open here".
    static var commandClick: Bool {
        guard let e = NSApp.currentEvent, e.type == .leftMouseDown || e.type == .leftMouseUp else { return false }
        return e.modifierFlags.contains(.command)
    }

    func openInNewWindow(_ path: String) {
        StallWatch.mark("opening \(path) in a new window")
        (NSApp.delegate as? AppDelegate)?.newWindow(path: path)
    }

    func open(_ items: [FileEntry]) {
        let folders = items.filter { isPlainFolder($0) }
        let others = items.filter { !isPlainFolder($0) }
        if BrowserPane.commandClick && !folders.isEmpty {
            for f in folders { openInNewWindow(f.path) }
        } else if folders.count == 1 && others.isEmpty {
            navigate(to: folders[0].path)
        } else {
            for f in folders { newTab(path: f.path) }
        }
        openFiles(others, with: nil)
    }

    /// 1.0.0-alpha.4: a double-click (or Cmd-Down in the contact sheet) on a file that is part of a larger
    /// selection opens all the selected files, as Finder does. Folders keep Find's behaviour.
    func openClicked(_ e: FileEntry) {
        let sel = selection
        if !isPlainFolder(e), sel.count > 1, sel.contains(where: { $0.path == e.path }) {
            open(sel.filter { !isPlainFolder($0) })
        } else {
            open([e])
        }
    }

    /// 1.0.0-alpha.4: files go to their application in ONE request per application, so Photoshop opens
    /// a range of RAWs in one Camera Raw session instead of one Camera Raw dialog after another.
    /// `chosenApp` nil = each file's default application (looked up by type, never by reading the file).
    func openFiles(_ files0: [FileEntry], with chosenApp: String?) {
        if files0.isEmpty { return }
        // 1.0.0-alpha.22 Archives: an index entry opens the real file, when its drive is connected.
        var files: [FileEntry] = []
        var offline: [String] = []
        var elvis = 0
        for f in files0 {
            // 1.0.0-alpha.134 Elvis: originals are not opened in this release (only thumbnails and previews).
            if ElvisCatalog.isElvis(f.path) { elvis += 1; continue }
            guard ArchiveCatalog.isArchive(f.path) else { files.append(f); continue }
            let cat = ArchiveCatalog.shared
            if let real = cat.connectedRealPath(f.path) {      // alpha.25: also for another Mac's index
                files.append(FileEntry(name: f.name, path: real, kind: f.kind, size: f.size, modified: f.modified, created: f.created,
                                       isHidden: false, linkToDirectory: false, device: 0, inode: 0, permissions: f.permissions))
            } else {
                offline.append(cat.driveName(f.path))
            }
        }
        if !offline.isEmpty {
            let names = Array(Set(offline)).sorted().map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
            showMessage(offline.count == 1 ? "This file's drive isn't connected" : "\(offline.count) files are on drives that aren't connected",
                        "Connect \(names) to open \(offline.count == 1 ? "it" : "them"). Archives shows what Find Anything indexed; nothing was changed.")
        }
        if elvis > 0 && offline.isEmpty {
            showMessage("Elvis items can't be opened here yet",
                        "This version of PhotoLab shows Elvis's thumbnails and previews only (Space shows the preview). Nothing was downloaded or changed in Elvis.")
        }
        if files.isEmpty { return }
        var paths = files.map { $0.path }
        // alpha.118: double-clicked files a plugin opens (.instabinder: InstaBinder) go to that plugin
        if chosenApp == nil { paths = PluginStore.shared.openWithPlugins(paths) }
        if paths.isEmpty { return }
        let groups = chosenApp.map { OpenGroups.all(paths, app: $0) }
            ?? OpenGroups.group(paths, appForExtension: BrowserPane.defaultApp(forExtension:))
        var failed: [String] = []
        for g in groups {
            // A single file with no chosen app keeps NSWorkspace.open (honours a per-file "Open with").
            if let app = g.app, g.paths.count > 1 || chosenApp != nil {
                if BrowserPane.openTogether(g.paths, app: app) {
                    Log.shared?.info("OPEN \(g.paths.count) file(s) in one request to \(Paths.lastComponent(app))")
                    continue
                }
                Log.shared?.warn("W-OPEN-1 one-request open refused by macOS (\(g.paths.count) files, \(Paths.lastComponent(app))); opening one by one")
            }
            for p in g.paths {
                let ok = chosenApp.map { NSWorkspace.shared.openFile(p, withApplication: $0) }
                    ?? NSWorkspace.shared.open(URL(fileURLWithPath: p))
                if !ok { failed.append(Paths.lastComponent(p)) }
            }
        }
        if failed.isEmpty { return }
        let appPart = chosenApp.map { " with \(Paths.lastComponent($0))" } ?? ""
        let why = chosenApp == nil ? "macOS has no application set to open \(failed.count == 1 ? "it" : "them"), or the application failed to start." : ""
        let what = failed.count == 1 ? "\"\(failed[0])\"" : "\(failed.count) items"
        showMessage("\(what) could not be opened\(appPart)", why)
    }

    /// The default application for a file extension, from the type alone (no file access, safe on shares).
    static func defaultApp(forExtension ext: String) -> String? {
        guard let uti = UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, ext as CFString, nil)?.takeRetainedValue(),
            let url = LSCopyDefaultApplicationURLForContentType(uti, .all, nil)?.takeRetainedValue() else { return nil }
        return (url as URL).path
    }

    /// Opens all the paths with one application in a single request (one Apple Event listing every
    /// file), by application path so the chosen copy of the app is used even when several versions
    /// share a bundle id. Available since 10.0; returns false if macOS refused.
    static func openTogether(_ paths: [String], app: String) -> Bool {
        let appURL = NSURL(fileURLWithPath: app) as CFURL
        let items = (paths.map { NSURL(fileURLWithPath: $0) } as NSArray) as CFArray
        var spec = LSLaunchURLSpec(appURL: Unmanaged.passUnretained(appURL),
                                   itemURLs: Unmanaged.passUnretained(items),
                                   passThruParams: nil,
                                   launchFlags: LSLaunchFlags(rawValue: 0x00000001),   // kLSLaunchDefaults
                                   asyncRefCon: nil)
        let status = withExtendedLifetime((appURL, items)) { LSOpenFromURLSpec(&spec, nil) }
        return status == noErr
    }

    @objc func openSelectedInNewTab(_ sender: Any?) {
        for e in selection where isPlainFolder(e) { newTab(path: e.path) }
    }

    @objc func openSelectedInNewPane(_ sender: Any?) {
        let folders = selection.filter { isPlainFolder($0) }
        if folders.isEmpty { host?.addPane(path: currentPath, after: self); return }
        var after: BrowserPane? = self
        for f in folders { after = host?.addPane(path: f.path, after: after) ?? after }
    }

    /// PhotoLab: every picture under the folder (all subfolders) in one contact sheet.
    @objc func openInContactSheetRecursive(_ sender: Any?) {
        guard let d = NSApp.delegate as? AppDelegate else { return }
        let folders = (isFTP ? [] : list.selectedRowEntries()).filter { isPlainFolder($0) }
        // alpha.90 (user): each folder in a new tab - never in place of the tab that is showing.
        for f in folders { d.openContactSheet(f.path, newTab: true, recursive: true, from: self) }
    }

    /// alpha.88: folders in the front combo window (each in a tab); a file: its folder, file selected.
    @objc func openInComboWindow(_ sender: Any?) {
        guard let d = NSApp.delegate as? AppDelegate else { return }
        let rows = isFTP ? [] : list.selectedRowEntries()
        let folders = rows.filter { isPlainFolder($0) }
        if !folders.isEmpty {
            for f in folders { d.openInCombo(f.path) }
            return
        }
        if let f = rows.first { d.openInCombo(Paths.parent(f.path), select: [f.name]) }
    }

    /// PhotoLab: folders in the contact sheet window (each in a tab); a file: its folder, file selected.
    @objc func openInContactSheet(_ sender: Any?) {
        guard let d = NSApp.delegate as? AppDelegate else { return }
        let rows = isFTP ? [] : list.selectedRowEntries()
        let folders = rows.filter { isPlainFolder($0) }
        if !folders.isEmpty {
            for f in folders { d.openContactSheet(f.path, newTab: true, from: self) }   // alpha.90 (user): never in place
            return
        }
        if let f = rows.first { d.openContactSheet(Paths.parent(f.path), select: [f.name], newTab: true, from: self) }
    }

    @objc func openSelectedInNewWindow(_ sender: Any?) {
        let folders = selection.filter { isPlainFolder($0) }
        if folders.isEmpty {
            (NSApp.delegate as? AppDelegate)?.newWindow(path: currentPath)
            return
        }
        for f in folders { (NSApp.delegate as? AppDelegate)?.newWindow(path: f.path) }
    }

    @objc func showPackageContents(_ sender: Any?) {
        guard let e = selection.first(where: { isPackageLike($0) }) else { NSSound.beep(); return }
        navigate(to: e.path)
    }

    /// 1.0.0-alpha.24 (user): opens the enclosing folder in a new window, with the item selected,
    /// and leaves this pane (e.g. the search results) as it is.
    @objc func showInEnclosingFolder(_ sender: Any?) {
        guard let e = selection.first else { NSSound.beep(); return }
        guard let c = (NSApp.delegate as? AppDelegate)?.newWindow(path: Paths.parent(e.path)), let p = c.panes.first else { return }
        // alpha.49: selected once the folder is read (selecting at once found nothing yet).
        p.navigate(to: Paths.parent(e.path), select: [e.name], addHistory: false)
    }

    @objc func openInTerminal(_ sender: Any?) {
        var folders = selection.filter { isPlainFolder($0) }.map { $0.path }
        if folders.isEmpty { folders = [selection.first.map { Paths.parent($0.path) } ?? currentPath] }
        for f in folders where !NSWorkspace.shared.openFile(f, withApplication: "Terminal") {
            showMessage("Terminal could not be opened at \"\(f)\"", "")
        }
    }

    /// Applications that can open a file (default first).
    func applicationsFor(_ path: String) -> [String] {
        let url = NSURL(fileURLWithPath: path) as CFURL
        var out: [String] = []
        if let def = LSCopyDefaultApplicationURLForURL(url, .all, nil)?.takeRetainedValue(), let p = (def as NSURL).path {
            out.append(p)
        }
        if let cfArr = LSCopyApplicationURLsForURL(url, .all)?.takeRetainedValue() {
            let arr = cfArr as NSArray
            for case let u as NSURL in arr {
                if let p = u.path, !out.contains(p) { out.append(p) }
            }
        }
        return out
    }

    @objc func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? String else { return }
        openFiles(selection, with: app)
    }

    @objc func openWithOther(_ sender: Any?) {
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        if let app = FolderChooser.chooseFiles(title: "Open With", prompt: "Open",
                                               message: "Choose an application to open the selected item\(sel.count == 1 ? "" : "s")",
                                               start: "/Applications", types: ["app"]).first {
            openFiles(sel, with: app)
        }
    }

    // MARK: Rename

    @objc func renameSelected(_ sender: Any?) {
        if Lockdown.refuses(.rename) { return }
        if let b = ftpBrowser { b.renameSelected(nil); return }
        // PhotoLab: one set row is one item to rename (in place; all its files follow the new name).
        let rows = isFTP ? [] : list.selectedRowEntries()
        if rows.count > 1 {
            BatchRenameSheet.show(selection, from: self)
            return
        }
        guard let e = rows.first else {
            NSSound.beep()
            return
        }
        beginInlineRename(e)
    }

    /// alpha.165: the batch rename box for the selection, even a single item (variables, formats).
    @objc func renameWithOptions(_ sender: Any?) {
        if Lockdown.refuses(.rename) { return }
        guard !isFTP, !selection.isEmpty else { NSSound.beep(); return }
        BatchRenameSheet.show(selection, from: self)
    }

    /// Option-click on a folder (list or grid): open it in a new pane.
    func openInNewPane(_ e: FileEntry) {
        guard isPlainFolder(e) else { return }
        host?.addPane(path: e.path, after: self)
    }

    /// The old dialog, used only when the item isn't on screen.
    func renameWithDialog(_ e: FileEntry) {
        if Lockdown.refuses(.rename) { return }
        var proposed = e.name
        while true {
            guard let newName = promptName(title: "Rename \"\(e.name)\"", info: "Enter a new name.", initial: proposed, button: "Rename") else { return }
            guard let again = applyRename(e, to: newName) else { return }
            proposed = again
        }
    }

    /// Check and perform a rename. Returns nil when finished (renamed, unchanged or cancelled),
    /// or the typed name when the user should keep editing it.
    func applyRename(_ e: FileEntry, to newName: String) -> String? {
        if newName == e.name || newName.isEmpty { return nil }
        if Lockdown.refuses(.rename) { return nil }
        if let why = FileOperations.nameProblem(newName) {
            showMessage("That name can't be used", "\"\(newName)\": \(why).")
            return newName
        }
        let oldExt = Paths.fileExtension(e.name), newExt = Paths.fileExtension(newName)
        if e.kind == .file && oldExt != newExt {
            let a = ThemedAlert()
            a.messageText = oldExt.isEmpty ? "Add the extension \".\(newExt)\"?" :
                (newExt.isEmpty ? "Remove the extension \".\(oldExt)\"?" : "Change the extension from \".\(oldExt)\" to \".\(newExt)\"?")
            a.informativeText = "The file's contents are not converted; other apps may treat it differently."
            a.addButton(withTitle: "Keep .\(oldExt.isEmpty ? "(none)" : oldExt)")
            a.addButton(withTitle: "Use .\(newExt.isEmpty ? "(none)" : newExt)")
            if a.runModal() == .alertFirstButtonReturn { return newName }
        }
        if newName.hasPrefix(".") && !e.name.hasPrefix(".") {
            let a = ThemedAlert()
            a.messageText = "Names starting with \".\" are hidden"
            a.informativeText = "\"\(newName)\" will be hidden unless Show Hidden Files is on."
            a.addButton(withTitle: "Use This Name")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { return nil }
        }
        // PhotoLab: renaming a set's row renames every member (DSC_1.NEF/.JPG/.xmp -> Job_1.NEF/.JPG/.xmp).
        // alpha.131: in a combining Contact Sheet too (its tile is the group); a separating view renames the file only.
        var members: [String] = []
        if list.groupSets {
            members = list.setMembers(of: e.path).map { $0.path }
        } else if viewMode == "photo" && combinesGroups && e.kind == .file {
            let dir = Paths.parent(e.path)
            members = PictureGroups.group(of: e.name, in: namesInMemory()[dir] ?? []).map { Paths.join(dir, $0) }
        }
        if members.count > 1, let work = PictureGroups.renames(members: members, owner: e.path, newOwnerName: newName) {
            do {
                let (pairs, rec) = try App.ops.renameBatch(work)
                registerUndo(rec)
                let newRep = pairs.first { $0.from == e.path }?.to ?? Paths.join(Paths.parent(e.path), newName)
                App.log.info("RENAME SET \(members.count) files -> \(FileSets.split(newName).stem)")
                afterRename(pairs, select: [newRep])
            } catch {
                showFailure("Rename failed", error)
            }
            return nil
        }
        do {
            let (newPath, rec) = try App.ops.rename(e.path, to: newName)
            registerUndo(rec)
            list.carryExpansion(from: e.path, to: newPath)
            if e.kind == .directory {
                NotificationCenter.default.post(name: .photoLabPathRenamed, object: nil, userInfo: ["from": e.path, "to": newPath])
            }
            if list.resultsMode {
                list.updateResult(e.path, to: newPath)
                if let f = photoFacts[e.path] { photoFacts[newPath] = f }
                grid.renamed([(from: e.path, to: newPath)])
            } else {
                afterRename([(from: e.path, to: newPath)], select: [newPath])
            }
        } catch {
            showFailure("Rename failed", error)
        }
        return nil
    }

    // MARK: New folder

    @objc func newFolder(_ sender: Any?) {
        if let b = ftpBrowser { b.newFolder(); return }
        if ElvisCatalog.isElvis(currentPath) { ElvisTransfer.newFolder(in: self); return }     // alpha.141: in Elvis, asked first
        if isEmptySheet { NSSound.beep(); return }      // alpha.80: the empty combo contact sheet is no folder
        let dir = targetFolder
        do {
            let (p, rec) = try App.ops.createFolder(in: dir)
            registerUndo(rec)
            pendingInlineRename = p
            refreshList(select: [p])
        } catch {
            showFailure("New folder failed", error)
        }
    }

    /// alpha.109 (user): a new folder in the folder this pane shows - whatever is selected (the toolbar button
    /// and the context menu's "New Folder in This Folder", for a folder with no empty space to right-click).
    @objc func newFolderHere(_ sender: Any?) {
        if let b = ftpBrowser { b.newFolder(); return }
        if isEmptySheet || currentPath.isEmpty || list.resultsMode { NSSound.beep(); return }
        do {
            let (p, rec) = try App.ops.createFolder(in: currentPath)
            registerUndo(rec)
            pendingInlineRename = p
            refreshList(select: [p])
            App.log.info("NEW FOLDER in the folder shown (toolbar / menu)")
        } catch {
            showFailure("New folder failed", error)
        }
    }

    /// alpha.71 / alpha.73 (user): right-click a folder > New Folder Inside. List view: an "untitled folder"
    /// is made inside it, the folder's row opens in place (the list stays where it is) and the new folder's
    /// name is edited in place, as with New Folder. The Contact Sheet can't show it inside its folder, so
    /// there the name is asked for. Made off the main thread (the folder may be on a share).
    @objc func newFolderInside(_ sender: Any?) {
        guard let f = selection.first, selection.count == 1, isPlainFolder(f) else { NSSound.beep(); return }
        let dir = f.path
        var name: String? = nil
        if viewMode != "list" {
            let a = ThemedAlert()
            a.messageText = "New folder inside \u{201C}\(Paths.lastComponent(dir))\u{201D}"
            let field = NSTextField(string: "untitled folder")
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 22)
            a.accessoryView = field
            _ = a.addButton(withTitle: "Create")
            _ = a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = field
            guard a.runModal() == .alertFirstButtonReturn else { return }
            let n = field.stringValue.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { return }
            if let why = FileOperations.nameProblem(n) { showMessage("\u{201C}\(n)\u{201D} can\u{2019}t be used", why); return }
            name = n
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let made: (String, UndoRecord)
                if let n = name { made = try App.ops.createFolder(in: dir, name: n) } else { made = try App.ops.createFolder(in: dir) }
                let (p, rec) = made
                DispatchQueue.main.async {
                    guard let s = self else { return }
                    s.registerUndo(rec)
                    App.log.info("NEW FOLDER inside a folder")
                    if s.viewMode == "list" && !s.list.resultsMode {
                        s.list.revealNewChild(p, in: dir) { entry in
                            guard let e = entry else { return }
                            s.list.select(paths: [p], scroll: true)
                            s.beginInlineRename(e)
                        }
                    } else {
                        s.refreshList(select: s.list.selectedPaths())
                    }
                }
            } catch {
                DispatchQueue.main.async { self?.showFailure("New folder failed", error) }
            }
        }
    }

    /// Finder's "New Folder with Selection": a new folder next to the items, with the items moved into it.
    @objc func newFolderWithSelection(_ sender: Any?) {
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        if Lockdown.refuses(.move) { return }
        let dir = Paths.parent(sel[0].path)
        if sel.contains(where: { Paths.parent($0.path) != dir }) {
            showMessage("Items are in different folders", "New Folder with Selection needs items from one folder.")
            return
        }
        // Review #18 (alpha.124): the folder is made and the items moved off the main thread (a share).
        let paths = sel.map { $0.path }
        // alpha.125 (user): the whole pictures go along in a view that combines; alpha.131: exactly the picked
        // files in one that separates.
        let combined = twinsGoAlong
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let moving = BrowserPane.operationPaths(paths, combined: combined)
                let (p, rec) = try App.ops.createFolder(in: dir, name: "New Folder With Items")
                let r = App.ops.move(moving, into: p, choose: { _ in .skip })
                DispatchQueue.main.async {
                    guard let s = self else { return }
                    s.registerUndo(rec)
                    if let u = r.undo { s.registerUndo(u) }
                    s.pendingInlineRename = p
                    s.refreshList(select: [p])
                    s.showReport("New Folder with Selection", r)
                }
            } catch {
                DispatchQueue.main.async { self?.showFailure("New folder failed", error) }
            }
        }
    }

    // MARK: Trash

    @objc func trashSelected(_ sender: Any?) {
        if let tv = editingText {
            tv.deleteToBeginningOfLine(nil)
            return
        }
        if Lockdown.refuses(.delete) { return }
        // FTP pane: delete on the server (files only, asks first) - never the local list behind it.
        if let b = ftpBrowser { b.deleteSelected(nil); return }
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        trashPaths(sel.map { $0.path }, selected: sel.count, twins: twinsGoAlong)
    }

    /// alpha.90: files dragged from this pane onto the Dock's Trash. Hidden JPEG twins go along, as with
    /// Cmd-Backspace; the list is read again afterwards.
    func trashDragged(_ paths: [String]) {
        if isFTP || paths.contains(where: { VirtualPlaces.isVirtual($0) }) { return }
        trashPaths(paths, selected: paths.count, twins: twinsGoAlong)
    }

    /// Move to the Trash (the menu, Cmd-Backspace, a drag to the Dock's Trash). Items that can't go to the
    /// Trash are offered Delete Immediately, as in Finder. Review #18 (alpha.124): the hidden twins are
    /// found and the items moved off the main thread (one request per item on a share); then the list.
    func trashPaths(_ paths: [String], selected: Int, twins: Bool = false) {
        if Lockdown.refuses(.delete) { return }
        let next = neighbourAfterRemoving(paths)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let all = twins ? BrowserPane.addingTwins(paths) : paths
            let r = App.ops.trash(all)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let u = r.undo { s.registerUndo(u) }
                if s.list.resultsMode {
                    s.showNotice("Moved \(r.done.count) item\(r.done.count == 1 ? "" : "s") to the Trash", "Search results are not updated automatically; run the search again to refresh them.")
                } else {
                    s.refreshList(select: r.done.isEmpty ? [] : next.map { [$0] } ?? [])
                }
                App.log.info("Trashed \(r.done.count) of \(selected) selected")
                // 0.18.4: like Finder - items that can't go to the Trash (a shared volume usually has none) can be
                // deleted immediately, after you confirm.
                let noTrash = r.failed.filter { if case .trashUnavailable = $0.error { return true }; return false }.map { $0.path }
                var rest = r
                rest.failed = r.failed.filter { f in !noTrash.contains(f.path) }
                if !rest.failed.isEmpty || !rest.notes.isEmpty { s.showReport("Move to Trash", rest) }
                if !noTrash.isEmpty { s.deleteImmediately(noTrash, becauseNoTrash: true) }
            }
        }
    }

    /// File > Delete Immediately... (Option-Cmd-Backspace), as in Finder.
    @objc func deleteImmediatelySelected(_ sender: Any?) {
        if Lockdown.refuses(.delete) { return }
        if let b = ftpBrowser { b.deleteSelected(nil); return }
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        deleteImmediately(sel.map { $0.path }, becauseNoTrash: false, twins: twinsGoAlong)
    }

    /// alpha.125 (user): what to select once `paths` are gone - the first item shown after the last of them
    /// (the Contact Sheet's tiles in their order, or the list's rows), or at the end the one before the first.
    /// Main thread; reads nothing.
    func neighbourAfterRemoving(_ paths: [String]) -> String? {
        if list.resultsMode || isFTP { return nil }
        let gone = Set(paths)
        let order = viewMode == "photo" ? grid.entries.map { $0.path } : list.allLoadedEntries.map { $0.path }
        guard let first = order.firstIndex(where: { gone.contains($0) }),
            let last = order.lastIndex(where: { gone.contains($0) }) else { return nil }
        if let after = order[(last + 1)...].first(where: { !gone.contains($0) }) { return after }
        return order[..<first].reversed().first(where: { !gone.contains($0) })
    }

    /// alpha.131: the view combines (PictureGroups): the whole groups go along (trash, delete, copy, move,
    /// drag); a view that separates acts on exactly the picked files. Main thread (it asks the pane).
    var twinsGoAlong: Bool { return combinesGroups }

    /// The paths and their group mates. Reads their folders: off the main thread (review #18).
    static func addingTwins(_ paths: [String]) -> [String] {
        return operationPaths(paths, combined: true)
    }

    /// Asks first (names the items), then deletes them permanently. No Undo. Review #18 (alpha.124): the
    /// twins and which items are folders are found off the main thread, then the question is asked.
    func deleteImmediately(_ paths: [String], becauseNoTrash: Bool, twins: Bool = false) {
        if Lockdown.refuses(.delete) { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let all = twins ? BrowserPane.addingTwins(paths) : paths
            let isFolder: [Bool] = all.map { p in var e: Int32 = 0; return Sys.lstatInfo(p, &e)?.isDirectory ?? false }
            DispatchQueue.main.async { self?.confirmDeleteImmediately(all, isFolder: isFolder, becauseNoTrash: becauseNoTrash) }
        }
    }

    private func confirmDeleteImmediately(_ paths: [String], isFolder: [Bool], becauseNoTrash: Bool) {
        if paths.isEmpty { return }
        let refused = paths.compactMap { p in FileOperations.deleteRefusal(p).map { (p, $0) } }
        if !refused.isEmpty {
            showMessage("Not deleted", refused.prefix(6).map { "\u{2022} \(Paths.lastComponent($0.0)): it is \($0.1)" }.joined(separator: "\n")
                        + "\n\nPhotoLab never deletes these. Nothing was deleted.")
            return
        }
        let names = paths.map { Paths.lastComponent($0) }
        let a = ThemedAlert()
        a.alertStyle = .critical
        let volume = Paths.lastComponent(VolumeRegistry.volumeRoot(paths[0]))
        a.messageText = paths.count == 1
            ? "Are you sure you want to delete \u{201C}\(names[0])\u{201D}?"
            : "Are you sure you want to delete these \(paths.count) items?"
        var info = becauseNoTrash
            ? "\(paths.count == 1 ? "This item" : "These items") can't be moved to the Trash" + (volume.isEmpty || volume == "/" ? "" : " on \u{201C}\(volume)\u{201D}") + ", so \(paths.count == 1 ? "it" : "they") will be deleted immediately. You can't undo this action.\n\n"
            : "\(paths.count == 1 ? "This item" : "These items") will be deleted immediately. You can't undo this action.\n\n"
        info += zip(names, isFolder).prefix(12).map { "\u{2022} " + $0.0 + ($0.1 ? "  (folder, with everything in it)" : "") }.joined(separator: "\n")
        if paths.count > 12 { info += "\n\u{2026} and \(paths.count - 12) more" }
        a.informativeText = info
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Delete")
        let next = neighbourAfterRemoving(paths)
        guard a.runModal() == .alertSecondButtonReturn else {
            App.log.info("Delete Immediately cancelled (\(paths.count) items)")
            return
        }
        runTask(title: "Deleting " + (paths.count == 1 ? "\u{201C}\(names[0])\u{201D}" : "\(paths.count) items"), indeterminate: true, work: { _ in
            App.ops.deleteImmediately(paths)
        }, done: { [weak self] r in
            guard let s = self else { return }
            App.log.info("Deleted immediately \(r.done.count) of \(paths.count)")
            if s.list.resultsMode {
                s.showNotice("Deleted \(r.done.count) item\(r.done.count == 1 ? "" : "s")", "Search results are not updated automatically; run the search again to refresh them.")
            } else {
                s.refreshList(select: r.done.isEmpty ? [] : next.map { [$0] } ?? [])
            }
            if !r.failed.isEmpty { s.showReport("Delete Immediately", r) }
        })
    }

    // MARK: Duplicate, compress, alias

    @objc func duplicateSelected(_ sender: Any?) {
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        if Lockdown.refuses(.copy) { return }
        let jobs = sel.map { e -> (String, String, String) in
            let ext = Paths.fileExtension(e.name)
            let base = Paths.baseName(e.name)
            let copyName = ext.isEmpty || e.kind == .directory ? "\(e.name) copy" : "\(base) copy.\(String(e.name.suffix(ext.count)))"
            return (e.path, Paths.parent(e.path), copyName)
        }
        runTask(title: "Duplicating " + (jobs.count == 1 ? "\"\(Paths.lastComponent(jobs[0].0))\"" : "\(jobs.count) items"), work: { t in
            var report = BatchReport()
            var made: [String] = []
            t.progress.plan(jobs.map { $0.0 })
            for (src, dir, wanted) in jobs {
                if t.isCancelled() { report.cancelled = true; break }
                let target = Paths.join(dir, FileOperations.uniqueName(for: wanted, in: dir))
                t.progress.begin(src)
                do {
                    let p = try App.ops.copyVerified(src, to: target, progress: t.progress)
                    t.progress.finish(src, ok: true)
                    made.append(p)
                    report.done.append((src, p))
                } catch let e as FileOpError {
                    t.progress.finish(src, ok: false, detail: e.description)
                    report.failed.append((src, e))
                } catch {
                    t.progress.finish(src, ok: false)
                    report.failed.append((src, FileOpError.refused("\(error)")))
                }
            }
            if !made.isEmpty { report.undo = .copied(made) }
            return report
        }, done: { [weak self] r in
            guard let s = self else { return }
            if let u = r.undo { s.registerUndo(u) }
            s.refreshList(select: r.done.map { $0.to })
            s.showReport("Duplicate", r)
        })
    }

    @objc func compressSelected(_ sender: Any?) {
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        let paths = sel.map { $0.path }
        var made = ""
        runBatch(title: "Compressing " + (paths.count == 1 ? "\"\(Paths.lastComponent(paths[0]))\"" : "\(paths.count) items"), work: { _ in
            var report = BatchReport()
            do {
                let (z, rec) = try App.ops.compress(paths)
                made = z
                report.done.append((paths[0], z))
                report.undo = rec
            } catch let e as FileOpError {
                report.failed.append((paths[0], e))
            } catch {
                report.failed.append((paths[0], FileOpError.refused("\(error)")))
            }
            return report
        }, done: { [weak self] r in
            guard let s = self else { return }
            if let u = r.undo { s.registerUndo(u) }
            s.refreshList(select: made.isEmpty ? [] : [made])
            s.showReport("Compress", r)
        })
    }

    @objc func makeAliasOfSelected(_ sender: Any?) {
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        var made: [String] = []
        for e in sel {
            do {
                let (a, rec) = try App.ops.makeAlias(e.path)
                registerUndo(rec)
                made.append(a)
            } catch {
                showFailure("Make Alias failed for \"\(e.name)\"", error)
            }
        }
        refreshList(select: made)
    }

    // MARK: Clipboard: copy, paste (copy here), move here

    @objc func copy(_ sender: Any?) {
        // alpha.122 (user): text selected in the preview (File Info, a text file) is copied as text.
        if FastPreview.shared.copySelectedText() { return }
        // 0.17.1: in an FTP pane, Copy remembers the server items; Paste in a local pane downloads them.
        if let b = ftpBrowser { b.copyToClipboard(); return }
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(sel.map { NSURL(fileURLWithPath: $0.path) })
        // Copied in Photography mode: Paste / Move Here bring the XMP sidecars along.
        FileDrag.photoClipboardStamp = combinesGroups ? pb.changeCount : -1   // alpha.131: copied in a combining view
    }

    /// The clipboard still holds what was copied in Photography mode.
    private var clipboardFromPhotoMode: Bool {
        return FileDrag.photoClipboardStamp >= 0 && FileDrag.photoClipboardStamp == NSPasteboard.general.changeCount
    }

    private func pasteboardPaths() -> [String] {
        let pb = NSPasteboard.general
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: opts) as? [URL] else { return [] }
        return urls.map { $0.path }
    }

    @objc func paste(_ sender: Any?) {
        if isEmptySheet { NSSound.beep(); return }      // alpha.80: nowhere to paste into
        // 0.17.1: Paste into an FTP pane uploads the copied files and folders (same as dragging them in).
        if let b = ftpBrowser {
            if FTPDragPayload.read(NSPasteboard.general) != nil {
                showMessage("Can't paste server items here", "Copying from one FTP folder to another isn't possible. Paste them into a folder on this Mac instead.", style: .informational)
                return
            }
            let local = pasteboardPaths()
            if local.isEmpty { NSSound.beep(); return }
            b.upload(local, into: b.path)
            return
        }
        // Copied in an FTP pane: download here.
        if let payload = FTPDragPayload.read(NSPasteboard.general) {
            downloadFTP(payload, into: targetFolder)
            return
        }
        let paths = pasteboardPaths()
        if paths.isEmpty { NSSound.beep(); return }
        transfer(paths, into: targetFolder, move: false, withSidecars: clipboardFromPhotoMode)
    }

    @objc func moveHere(_ sender: Any?) {
        let paths = pasteboardPaths()
        if paths.isEmpty { NSSound.beep(); return }
        transfer(paths, into: targetFolder, move: true, withSidecars: clipboardFromPhotoMode)
        NSPasteboard.general.clearContents()
    }

    @objc func moveTo(_ sender: Any?) {
        chooseDestination(move: true)
    }

    @objc func copyTo(_ sender: Any?) {
        chooseDestination(move: false)
    }

    private func chooseDestination(move: Bool) {
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        if Lockdown.refuses(move: move) { return }
        guard let dest = FolderChooser.choose(title: move ? "Move To" : "Copy To", prompt: move ? "Move Here" : "Copy Here", start: currentPath,
                                              message: "\(move ? "Move" : "Copy") \(sel.count) item\(sel.count == 1 ? "" : "s") to:") else { return }
        transfer(sel.map { $0.path }, into: dest, move: move, withSidecars: combinesGroups)
    }

    /// Copy or move items into a folder. Name clashes are decided up front, then the work runs in the background.
    /// `withSidecars`: from a view that combines - each picture's whole group goes along (alpha.131, PictureGroups).
    /// alpha.102 (user: a drop of 1,400 files took 10 s before anything happened): the look-ups before the
    /// questions (twins, sidecars, name clashes, Trash on each volume) run in the background - the drop
    /// returns at once and a share is never read on the main thread; only the questions come back to it.
    func transfer(_ picked: [String], into dest: String, move: Bool, withSidecars: Bool = false,
                  then: ((BatchReport) -> Void)? = nil) {
        if Lockdown.refuses(move: move) { return }
        let t0 = Date()
        func ms() -> Int { return Int(Date().timeIntervalSince(t0) * 1000) }
        App.log.info("DROP-T start: \(picked.count) item(s), sidecars \(withSidecars ? "yes" : "no"), folders in memory \(FileDrag.photoDragFolders.count)")
        let folderNames = FileDrag.photoDragFolders          // the drag's listings (cleared when the drop returns)
        if picked.count >= 50 { statusNote("Preparing to \(move ? "move" : "copy") \(picked.count) items\u{2026}") }   // shown at once
        func namesIn(_ d: String) -> [String] { return folderNames[d] ?? ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var sources = picked
            let sidecarNotes: [String] = []
            if withSidecars {
                // alpha.131: from a view that combines, each picture's whole group goes along (PictureGroups;
                // alpha.28: from the drag's listing in memory when it has the folder).
                sources = PictureGroups.expand(picked, list: { d in namesIn(d) })
                App.log.info("DROP-T groups: \(sources.count - picked.count) file(s) go along at \(ms()) ms")
            }
            let inSources = Set(sources)
            let clashes = FileOperations.conflicts(sources, into: dest).map { Paths.lastComponent($0) }
                .filter { n in !(move && inSources.contains(Paths.join(dest, n))) }
            App.log.info("DROP-T name check: \(clashes.count) clash(es) at \(ms()) ms")
            // PhotoLab S1: a share has no Trash - Replace then deletes the old FILE permanently.
            let destNoTrash = !App.ops.hasTrash(dest)
            // S2: the Trash asked once per volume, not once per file
            let destRoot = VolumeRegistry.volumeRoot(dest)
            var trashOf: [String: Bool] = [:]
            let noTrashOrigins: [String] = move ? sources.filter { p in
                let root = VolumeRegistry.volumeRoot(p)
                if root == destRoot { return false }
                if let h = trashOf[root] { return !h }
                let h = App.ops.hasTrash(p)
                trashOf[root] = h
                return !h
            } : []
            App.log.info("DROP-T trash check at \(ms()) ms")
            DispatchQueue.main.async {
                guard let s = self else { return }
                if picked.count >= 50 { s.statusNote(nil) }
                s.transferAsked(sources: sources, sidecarNotes: sidecarNotes, clashes: clashes, destNoTrash: destNoTrash,
                                noTrashOrigins: noTrashOrigins, dest: dest, move: move, t0: t0, then: then)
            }
        }
    }

    /// The questions (name clashes, a volume without a Trash), then the transfer itself.
    private func transferAsked(sources: [String], sidecarNotes: [String], clashes: [String], destNoTrash: Bool,
                               noTrashOrigins: [String], dest: String, move: Bool, t0: Date, then: ((BatchReport) -> Void)?) {
        var decisions: [String: ConflictChoice] = [:]
        var applyAll: ConflictChoice? = nil
        // PhotoLab S1: a share has no Trash - Replace then deletes the old FILE permanently, after the new
        // one is in place and verified. The dialog says so; choosing Replace there is the confirmation.
        for name in clashes {
            if let all = applyAll {
                decisions[name] = all
                continue
            }
            let a = ThemedAlert()
            a.messageText = "An item named \"\(name)\" already exists in \"\(Paths.lastComponent(dest))\"."
            if destNoTrash {
                a.informativeText = "Keep Both adds a number to the new item's name. \"\(Paths.lastComponent(dest))\" is on a volume without a Trash: Replace deletes the existing file permanently, only after the new one is copied in and verified. It can't be undone. Folders are never replaced here."
            } else {
                a.informativeText = "Keep Both adds a number to the new item's name. Replace moves the existing item to the Trash first; nothing is overwritten."
            }
            a.addButton(withTitle: "Keep Both")
            a.addButton(withTitle: "Skip")
            a.addButton(withTitle: destNoTrash ? "Replace (Delete Old)" : "Replace")
            a.addButton(withTitle: "Stop")
            if clashes.count > 1 {
                a.showsSuppressionButton = true
                a.suppressionButton?.title = "Apply to all \(clashes.count) name clashes"
            }
            let resp = a.runModal()
            let choice: ConflictChoice
            switch resp {
            case .alertFirstButtonReturn: choice = .keepBoth
            case .alertSecondButtonReturn: choice = .skip
            case .alertThirdButtonReturn: choice = .replace
            default: choice = .cancel
            }
            if choice == .cancel {
                App.log.info("Transfer stopped by user at name clash \(name)")
                return
            }
            decisions[name] = choice
            if a.suppressionButton?.state == .on { applyAll = choice }
        }
        let replaceWithoutTrash = destNoTrash && decisions.values.contains(.replace)
        // PhotoLab S2: moving to another volume from a share without a Trash - the originals are deleted
        // after their copies are verified (if they did not change meanwhile). Asked once.
        var moveNow = move
        var deleteOriginals = false
        if !noTrashOrigins.isEmpty {
            let a = ThemedAlert()
            let vol = Paths.lastComponent(VolumeRegistry.volumeRoot(noTrashOrigins[0]))
            a.messageText = "Move \(noTrashOrigins.count == 1 ? "\"\(Paths.lastComponent(noTrashOrigins[0]))\"" : "\(noTrashOrigins.count) items") from \"\(vol)\", which has no Trash?"
            a.informativeText = "Each original is deleted only after its copy is verified, and only if it did not change while it was copied. This can't be undone. Copy Instead keeps the originals."
            a.addButton(withTitle: "Move")
            a.addButton(withTitle: "Copy Instead")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: deleteOriginals = true
            case .alertSecondButtonReturn: moveNow = false
            default:
                App.log.info("Move from a volume without a Trash cancelled by user")
                return
            }
            App.log.info(deleteOriginals ? "Move from a volume without a Trash confirmed: \(noTrashOrigins.count) originals deleted after verified copies"
                                         : "Move from a volume without a Trash: copying instead")
        }
        let move = moveNow
        let verb = move ? "Moving" : "Copying"
        let what = sources.count == 1 ? "\"\(Paths.lastComponent(sources[0]))\"" : "\(sources.count) items"
        // alpha.32: the panes leave these folders alone until the transfer is done (BusyFolders).
        let busy = Array(Set(sources.map { Paths.parent($0) } + [dest]))
        BusyFolders.begin(busy)
        runTask(title: "\(verb) \(what) to \"\(Paths.lastComponent(dest))\"", work: { t in
            // A clash that appears after the questions (something new arrived) is skipped, never overwritten.
            let choose: (String) -> ConflictChoice = { n in decisions[n] ?? .skip }
            t.progress.plan(sources)
            App.log.info("DROP-T planned at \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            // alpha.32: the pace, every 10 s while it runs (a slow move shows whether it slows down).
            let finished = AtomicInt()
            func pace() {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                    if finished.value != 0 { return }
                    let p = t.progress.snapshot()
                    App.log.info("DROP-T progress \(p.filesDone)/\(p.filesTotal) at \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
                    pace()
                }
            }
            pace()
            defer { finished.value = 1 }
            if move {
                return App.ops.move(sources, into: dest, choose: choose, isCancelled: t.isCancelled, progress: t.progress,
                                    replaceWithoutTrash: replaceWithoutTrash, deleteOriginalsWithoutTrash: deleteOriginals)
            }
            return App.ops.copy(sources, into: dest, choose: choose, isCancelled: t.isCancelled, progress: t.progress,
                                replaceWithoutTrash: replaceWithoutTrash)
        }, done: { [weak self] result in
            guard let s = self else { return }
            var r = result
            r.notes.append(contentsOf: sidecarNotes)
            if let u = r.undo { s.registerUndo(u) }
            App.log.info("DROP-T done: \(r.done.count) moved/copied at \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            let held = BusyFolders.end(busy)
            if held > 0 { App.log.info("DROP-T \(held) folder reload(s) / detail read(s) waited for the transfer") }
            if move && !r.done.isEmpty {
                PhotoFactsStore.shared.moved(r.done)   // details already read go with the moved pictures
                NotificationCenter.default.post(name: .findItemsMoved, object: s, userInfo: ["paths": r.done.map { $0.from }])
            }
            s.refreshList(select: r.done.map { $0.to })
            s.showReport(move ? "Move" : "Copy", r)
            then?(r)
        })
    }

    /// 0.17: file work runs in the background and shows in the Copies window (Window > Copies) with
    /// progress bars, Stop and diagnostics; the window you work in is never blocked.
    /// Stop takes effect safely: an item being copied is finished or its unfinished copy is removed.
    func runBatch(title: String, work: @escaping (@escaping () -> Bool) -> BatchReport, done: @escaping (BatchReport) -> Void) {
        runTask(title: title, indeterminate: true, work: { t in work(t.isCancelled) }, done: done)
    }

    /// As runBatch, with byte progress (copies and moves).
    func runTask(title: String, indeterminate: Bool = false, work: @escaping (CopyTask) -> BatchReport, done: @escaping (BatchReport) -> Void) {
        let started = Date()
        CopiesCenter.shared.run(title, indeterminate: indeterminate, work: work, done: { r in
            App.log.info("\(title) finished in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            done(r)
        })
    }

    // MARK: Colour labels

    /// Finder-style row of colour dots for the context menu.
    func colorLabelItem(_ sel: [FileEntry]) -> NSMenuItem {
        let item = NSMenuItem(title: "Tags", action: nil, keyEquivalent: "")
        let view = ColorLabelMenuView(frame: NSRect(x: 0, y: 0, width: 58 + 7 * 24 + 12, height: 28))
        var applied = Set<Int>()
        let perItem = sel.map { Set(TagCache.shared.colorsNow($0.path)) }
        for i in 0..<ColorLabel.names.count where !perItem.isEmpty && perItem.allSatisfyCompat({ $0.contains(i) }) {
            applied.insert(i)
        }
        view.applied = applied
        // alpha.131: in a view that combines, the whole groups get the label (from the listing in memory).
        let names = combinesGroups ? namesInMemory() : [:]
        let paths = PictureGroups.forOperation(sel.map { $0.path }, combined: combinesGroups, list: { names[$0] ?? [] })
        view.onPick = { [weak self] idx in
            // Run after the menu has closed.
            DispatchQueue.main.async { self?.applyColorLabel(paths, idx) }
        }
        item.view = view
        return item
    }

    func applyColorLabel(_ paths: [String], _ idx: Int) {
        let r = App.ops.toggleColorLabel(paths, colorIndex: idx)
        if let u = r.undo { registerUndo(u) }
        TagCache.shared.forget(paths)
        list.table.reloadData()
        if !r.failed.isEmpty { showReport("Color Label", r) }
    }

    // MARK: Paths, names, info

    @objc func copyPath(_ sender: Any?) {
        let sel = selection
        let paths = sel.isEmpty ? [currentPath] : sel.map { $0.path }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc func copyName(_ sender: Any?) {
        let sel = selection
        if sel.isEmpty { NSSound.beep(); return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(sel.map { $0.name }.joined(separator: "\n"), forType: .string)
    }

    @objc func revealInFinder(_ sender: Any?) {
        let sel = selection
        let urls = sel.isEmpty ? [URL(fileURLWithPath: currentPath)] : sel.map { URL(fileURLWithPath: $0.path) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func addToSidebar(_ sender: Any?) {
        let sel = selection.filter { $0.isFolderLike }
        let paths = sel.isEmpty ? [currentPath] : sel.map { $0.path }
        var favs = Prefs.favorites
        for p in paths where !favs.contains(p) { favs.append(p) }
        Prefs.favorites = favs
    }

    /// alpha.174: the mounted volumes Eject works on - those selected or, with nothing selected, the one
    /// whose top folder this pane shows. Never the startup disk.
    var ejectTargets: [String] {
        if isFTP { return [] }
        let sel = selection.map { $0.path }
        return (sel.isEmpty ? [currentPath] : sel).filter { p in
            Volumes.isEjectable(p) && VolumeRegistry.shared.volumes.contains { $0.path == p && !$0.isRoot }
        }
    }

    /// Cmd-E.
    @objc func ejectSelected(_ sender: Any?) {
        let v = ejectTargets
        if v.isEmpty { NSSound.beep(); return }
        for p in v { (NSApp.delegate as? AppDelegate)?.ejectVolume(p) }
    }

    @objc func getInfo(_ sender: Any?) {
        // alpha.73 (user): the Cmd-I key in the Contact Sheet opens the Metadata Template (the menu item still
        // opens Get Info there).
        if viewMode == "photo", let ev = NSApp.currentEvent, ev.type == .keyDown,
            ev.charactersIgnoringModifiers?.lowercased() == "i", ev.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
            metadataTemplate(sender)
            return
        }
        let sel = selection
        var targets: [FileEntry] = sel
        if targets.isEmpty {
            var e: Int32 = 0
            if let me = FileEntry.make(path: currentPath, err: &e) { targets = [me] }
        }
        for t in targets.prefix(10) { InfoWindowController.show(t) }
    }

    @objc func selectAllOfKind(_ sender: Any?) {
        guard let e = selection.first, e.kind != .directory else { NSSound.beep(); return }
        list.selectAll(withExtension: e.ext)
    }

    // MARK: View and Go

    @objc func refresh(_ sender: Any?) {
        if let b = ftpBrowser { b.refresh(); return }   // Cmd-R in an FTP pane re-reads the server folder
        ListingCache.shared.forget(currentPath)
        list.clearFolderSizes()
        TagCache.shared.clear()
        photoFactsFolder = ""   // photography mode re-checks ratings (unchanged files come from memory)
        // alpha.41: Photography mode with Subfolders on: read the whole tree again.
        if recursiveRoot != nil { startRecursive(); host?.sidebar.rebuild(currentPath: currentPath); return }
        list.reload(showHidden: Prefs.showHidden)
        host?.sidebar.rebuild(currentPath: currentPath)
    }

    @objc func sortByMenu(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let col = SortColumn(rawValue: key) else { return }
        let asc = list.spec.column == col ? !list.spec.ascending : (col == .name || col == .kind)
        if col == .added && !Prefs.visibleColumns.contains("added") { list.setColumn("added", visible: true) }
        list.setSort(col, ascending: asc)
    }

    @objc func toggleColumnMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        list.setColumn(id, visible: !Prefs.visibleColumns.contains(id))
    }

    @objc func goToFolder(_ sender: Any?) {
        pathBar.beginEditing()
    }

    @objc func goHome(_ sender: Any?) { navigate(to: NSHomeDirectory()) }
    @objc func goDesktop(_ sender: Any?) { navigate(to: NSHomeDirectory() + "/Desktop") }
    @objc func goDocuments(_ sender: Any?) { navigate(to: NSHomeDirectory() + "/Documents") }
    @objc func goDownloads(_ sender: Any?) { navigate(to: NSHomeDirectory() + "/Downloads") }
    @objc func goPictures(_ sender: Any?) { navigate(to: NSHomeDirectory() + "/Pictures") }
    @objc func goApplications(_ sender: Any?) { navigate(to: "/Applications") }
    @objc func goComputer(_ sender: Any?) { navigate(to: "/") }
    @objc func goVolumes(_ sender: Any?) { navigate(to: "/Volumes") }

    @objc func newTabCommand(_ sender: Any?) { tabBarNew() }   // alpha.107: empty in a Contact Sheet
    @objc func closeTabCommand(_ sender: Any?) { tabBarClose(active) }

    @objc func nextTab(_ sender: Any?) {
        if tabs.count < 2 { return }
        tabBarSelect((active + 1) % tabs.count)
    }

    @objc func previousTab(_ sender: Any?) {
        if tabs.count < 2 { return }
        tabBarSelect((active - 1 + tabs.count) % tabs.count)
    }

    @objc func moveWindowToQuarter(_ sender: NSMenuItem) {
        guard let w = window, let q = Quarter(rawValue: sender.tag) else { return }
        WindowPlacementManager.shared.move(w, to: q)
    }

    // MARK: Context menus (Finder's items plus a few Find additions)

    private func menuItem(_ title: String, _ action: Selector, _ represented: Any? = nil) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
        mi.target = self
        mi.representedObject = represented
        return mi
    }

    private func sortMenu() -> NSMenu {
        let sub = NSMenu(title: "Sort By")
        let opts: [(String, String)] = [("Name", "name"), ("Kind", "kind"), ("Date Modified", "modified"),
                                        ("Date Created", "created"), ("Date Added", "added"), ("Size", "size")]
        for (t, k) in opts {
            let mi = menuItem(t, #selector(sortByMenu(_:)), k)
            if list.spec.column.rawValue == k { mi.state = .on }
            sub.addItem(mi)
        }
        sub.addItem(NSMenuItem.separator())
        let ff = NSMenuItem(title: "Keep Folders on Top", action: #selector(AppDelegate.toggleFoldersFirst(_:)), keyEquivalent: "")
        ff.target = NSApp.delegate
        ff.state = Prefs.foldersFirst ? .on : .off
        sub.addItem(ff)
        return sub
    }

    private func columnsMenu() -> NSMenu {
        let sub = NSMenu(title: "Show Columns")
        let opts: [(String, String)] = [("Date Modified", "modified"), ("Date Created", "created"), ("Date Added", "added"),
                                        ("Size", "size"), ("Kind", "kind")]
        for (t, k) in opts {
            let mi = menuItem(t, #selector(toggleColumnMenu(_:)), k)
            mi.state = Prefs.visibleColumns.contains(k) ? .on : .off
            sub.addItem(mi)
        }
        return sub
    }

    private func addSub(_ m: NSMenu, _ title: String, _ sub: NSMenu) {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.submenu = sub
        m.addItem(mi)
    }

    // MARK: alpha.36 (user): right-click a folder in the path bar

    func pathBarMenu(for folder: String) -> NSMenu? {
        if isFTP { return nil }
        let m = NSMenu()
        let archive = VirtualPlaces.isVirtual(folder)
        m.addItem(menuItem("Open", #selector(crumbOpen(_:)), folder))
        m.addItem(menuItem("Open in New Tab", #selector(crumbOpenInNewTab(_:)), folder))
        m.addItem(menuItem("Open in New Pane", #selector(crumbOpenInNewPane(_:)), folder))
        m.addItem(menuItem("Open in New Window", #selector(crumbOpenInNewWindow(_:)), folder))
        if archive { return m }
        m.addItem(menuItem("Open in Contact Sheet", #selector(crumbContactSheet(_:)), folder))
        m.addItem(NSMenuItem.separator())
        m.addItem(menuItem("New Folder Here", #selector(crumbNewFolder(_:)), folder))
        let clip = !pasteboardPaths().isEmpty
        let paste = menuItem("Paste Items Here (Copy)", #selector(crumbPaste(_:)), folder)
        let moveIn = menuItem("Move Items Here", #selector(crumbMoveHere(_:)), folder)
        paste.isEnabled = clip; moveIn.isEnabled = clip
        m.autoenablesItems = false
        m.addItem(paste)
        m.addItem(moveIn)
        m.addItem(NSMenuItem.separator())
        m.addItem(menuItem("Get Info", #selector(crumbGetInfo(_:)), folder))
        m.addItem(menuItem("Copy Path", #selector(crumbCopyPath(_:)), folder))
        m.addItem(menuItem("Show in Finder", #selector(crumbShowInFinder(_:)), folder))
        m.addItem(menuItem("Open in Terminal", #selector(crumbTerminal(_:)), folder))
        m.addItem(menuItem("Add to Sidebar", #selector(crumbAddToSidebar(_:)), folder))
        return m
    }

    private func crumbPath(_ sender: Any?) -> String? { return (sender as? NSMenuItem)?.representedObject as? String }

    @objc func crumbOpen(_ sender: Any?) { if let p = crumbPath(sender) { navigate(to: p) } }
    @objc func crumbOpenInNewTab(_ sender: Any?) { if let p = crumbPath(sender) { newTab(path: p) } }
    @objc func crumbOpenInNewPane(_ sender: Any?) { if let p = crumbPath(sender) { _ = host?.addPane(path: p, after: self) } }
    @objc func crumbOpenInNewWindow(_ sender: Any?) {
        if let p = crumbPath(sender) { _ = (NSApp.delegate as? AppDelegate)?.newWindow(path: p) }
    }
    @objc func crumbContactSheet(_ sender: Any?) {
        if let p = crumbPath(sender) { (NSApp.delegate as? AppDelegate)?.openContactSheet(p, newTab: true, from: self) }
    }
    @objc func crumbNewFolder(_ sender: Any?) {
        guard let p = crumbPath(sender) else { return }
        do {
            let (made, rec) = try App.ops.createFolder(in: p)
            registerUndo(rec)
            if p == currentPath { pendingInlineRename = made; refreshList(select: [made]) }
            else { NotificationCenter.default.post(name: .findFoldersChanged, object: nil, userInfo: ["folders": [p]]) }
        } catch {
            showFailure("New folder failed", error)
        }
    }
    @objc func crumbPaste(_ sender: Any?) {
        guard let p = crumbPath(sender) else { return }
        let paths = pasteboardPaths()
        if paths.isEmpty { NSSound.beep(); return }
        transfer(paths, into: p, move: false, withSidecars: clipboardFromPhotoMode)
    }
    @objc func crumbMoveHere(_ sender: Any?) {
        guard let p = crumbPath(sender) else { return }
        let paths = pasteboardPaths()
        if paths.isEmpty { NSSound.beep(); return }
        transfer(paths, into: p, move: true, withSidecars: clipboardFromPhotoMode)
        NSPasteboard.general.clearContents()
    }
    @objc func crumbGetInfo(_ sender: Any?) {
        guard let p = crumbPath(sender) else { return }
        var e: Int32 = 0
        if let me = FileEntry.make(path: p, err: &e) { InfoWindowController.show(me) }
    }
    @objc func crumbCopyPath(_ sender: Any?) {
        guard let p = crumbPath(sender) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(p, forType: .string)
    }
    @objc func crumbShowInFinder(_ sender: Any?) {
        if let p = crumbPath(sender) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
    }
    @objc func crumbTerminal(_ sender: Any?) {
        guard let p = crumbPath(sender) else { return }
        if !NSWorkspace.shared.openFile(p, withApplication: "Terminal") { showMessage("Terminal could not be opened there", "") }
    }
    @objc func crumbAddToSidebar(_ sender: Any?) {
        guard let p = crumbPath(sender) else { return }
        var favs = Prefs.favorites
        if !favs.contains(p) { favs.append(p); Prefs.favorites = favs }
    }

    func buildContextMenu() -> NSMenu {
        if ElvisCatalog.isElvis(currentPath) && ftpBrowser == nil { return elvisContextMenu() }   // alpha.149: Elvis's own
        let m = NSMenu()
        let sel = selection
        if sel.isEmpty {
            m.addItem(menuItem("New Folder", #selector(newFolder(_:))))
            m.addItem(NSMenuItem.separator())
            m.addItem(menuItem("Get Info", #selector(getInfo(_:))))
            m.addItem(menuItem("Copy Info as Text", #selector(copyInfoAsText(_:))))
            m.addItem(NSMenuItem.separator())
            m.addItem(menuItem("Paste Items (Copy Here)", #selector(paste(_:))))
            m.addItem(menuItem("Move Items Here", #selector(moveHere(_:))))
            m.addItem(NSMenuItem.separator())
            addSub(m, "Sort By", sortMenu())
            addSub(m, "Show Columns", columnsMenu())
            let hid = NSMenuItem(title: "Show Hidden Files", action: #selector(AppDelegate.toggleHidden(_:)), keyEquivalent: "")
            hid.target = NSApp.delegate
            hid.state = Prefs.showHidden ? .on : .off
            m.addItem(hid)
            m.addItem(NSMenuItem.separator())
            m.addItem(menuItem("Search in This Folder", #selector(searchHere(_:))))
            m.addItem(menuItem("Copy Path of This Folder", #selector(copyPath(_:))))
            m.addItem(menuItem("Open in Terminal", #selector(openInTerminal(_:))))
            m.addItem(menuItem("Show This Folder in Finder", #selector(revealInFinder(_:))))
            m.addItem(menuItem("Add This Folder to Sidebar", #selector(addToSidebar(_:))))
            m.addItem(menuItem("Open This Folder in New Window", #selector(openSelectedInNewWindow(_:))))
            m.addItem(NSMenuItem.separator())
            m.addItem(menuItem("Refresh", #selector(refresh(_:))))
            return m
        }

        let one = sel.count == 1 ? sel[0] : nil
        // Short labels: long file names made the menu hard to read. Several items show the count only.
        let quoted = one == nil ? "\(sel.count) Items" : ""
        let hasFolders = sel.contains(where: { isPlainFolder($0) })

        m.addItem(menuItem("Open", #selector(openSelected(_:))))
        if hasFolders {
            m.addItem(menuItem("Open in Contact Sheet", #selector(openInContactSheet(_:))))
            m.addItem(menuItem("Open in Contact Sheet with All Subfolders", #selector(openInContactSheetRecursive(_:))))
            if ftpBrowser == nil { m.addItem(menuItem("Open in Combo Window", #selector(openInComboWindow(_:)))) }
        } else if let f = one, f.kind == .file {
            m.addItem(menuItem("Open Enclosing Folder in Contact Sheet", #selector(openInContactSheet(_:))))
            if ftpBrowser == nil { m.addItem(menuItem("Open in Combo Window", #selector(openInComboWindow(_:)))) }
        }
        if hasFolders {
            m.addItem(menuItem("Open in New Tab", #selector(openSelectedInNewTab(_:))))
            m.addItem(menuItem("Open in New Pane", #selector(openSelectedInNewPane(_:))))
            m.addItem(menuItem("Open in New Window", #selector(openSelectedInNewWindow(_:))))
        }
        // alpha.71 (user): a new folder inside the folder right-clicked
        // alpha.73: Rotate Left / Right for pictures in the Contact Sheet (Cmd-[ / Cmd-] there).
        if viewMode == "photo", sel.contains(where: { $0.kind == .file && PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }) {
            let l = menuItem("Rotate Left", #selector(rotateLeft(_:))); l.keyEquivalent = "["; l.keyEquivalentModifierMask = .command
            let r = menuItem("Rotate Right", #selector(rotateRight(_:))); r.keyEquivalent = "]"; r.keyEquivalentModifierMask = .command
            m.addItem(l); m.addItem(r)
            m.addItem(NSMenuItem.separator())
        }
        if let f = one, isPlainFolder(f), ftpBrowser == nil {
            m.addItem(menuItem("New Folder Inside", #selector(newFolderInside(_:))))
        }
        // alpha.109 (user): a new folder in the folder shown, even with something selected
        m.addItem(menuItem("New Folder in This Folder", #selector(newFolderHere(_:))))
        if let first = sel.first, !isPlainFolder(first) {
            let sub = NSMenu()
            let apps = applicationsFor(first.path)
            for (i, app) in apps.prefix(20).enumerated() {
                let name = Paths.baseName(Paths.lastComponent(app)) + (i == 0 ? " (default)" : "")
                let mi = menuItem(name, #selector(openWithApp(_:)), app)
                mi.image = IconCache.shared.icon(forPath: app)
                sub.addItem(mi)
                if i == 0 && apps.count > 1 { sub.addItem(NSMenuItem.separator()) }
            }
            if !apps.isEmpty { sub.addItem(NSMenuItem.separator()) }
            sub.addItem(menuItem("Other", #selector(openWithOther(_:))))
            addSub(m, "Open With", sub)
        }
        if let e = one, isPackageLike(e) {
            m.addItem(menuItem("Show Package Contents", #selector(showPackageContents(_:))))
        }
        if list.resultsMode {
            m.addItem(menuItem("Show in Enclosing Folder", #selector(showInEnclosingFolder(_:))))
        }
        m.addItem(NSMenuItem.separator())
        m.addItem(menuItem("Move to Trash", #selector(trashSelected(_:))))
        let di = menuItem("Delete Immediately", #selector(deleteImmediatelySelected(_:)))
        di.isAlternate = true                  // shown instead of Move to Trash while Option is held (Finder)
        di.keyEquivalentModifierMask = [.option]
        m.addItem(di)
        m.addItem(NSMenuItem.separator())
        m.addItem(menuItem("Get Info", #selector(getInfo(_:))))
        if !ejectTargets.isEmpty { m.addItem(menuItem("Eject", #selector(ejectSelected(_:)))) }
        if one != nil || list.selectedRowEntries().count == 1 {
            m.addItem(menuItem("Rename", #selector(renameSelected(_:))))
            // alpha.165 (user): the rename box (with its variables) for one item too
            if !isFTP && !VirtualPlaces.isVirtual(currentPath) { m.addItem(menuItem("Rename with Options\u{2026}", #selector(renameWithOptions(_:)))) }
        } else if sel.count > 1 {
            m.addItem(menuItem("Rename \(sel.count) Items", #selector(renameSelected(_:))))
        }
        if !list.resultsMode || subfoldersOn {
            m.addItem(menuItem("Find and Replace", #selector(findAndReplace(_:))))
        }
        m.addItem(menuItem(("Compress " + quoted).trimmingCharacters(in: .whitespaces), #selector(compressSelected(_:))))
        m.addItem(menuItem("Duplicate", #selector(duplicateSelected(_:))))
        m.addItem(menuItem("Make Alias", #selector(makeAliasOfSelected(_:))))
        m.addItem(menuItem("Preview", #selector(fastPreview(_:))))
        m.addItem(menuItem("Quick Look", #selector(quickLook(_:))))
        // alpha.165 (user: Find Similar Pictures missing in the list): counted by rows - in the list a RAW + JPEG
        // set is one row but two entries, which made one picture count as two.
        let pics = list.selectedRowEntries().filter { $0.kind == .file && PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }.count
        if pics >= 2 && pics <= 4 { m.addItem(menuItem("Compare \(pics) Pictures", #selector(compareSelected(_:)))) }
        if pics >= 1 && !isFTP && !VirtualPlaces.isVirtual(currentPath) {      // PhotoLab P22
            // alpha.97 (user): the face tools and the Goodbye Drill in one Faces submenu.
            let faces = NSMenu()
            faces.addItem(menuItem(pics == 1 ? "Identify Faces" : "Identify Faces in \(pics) Pictures", #selector(identifyFacesInSelection(_:))))
            faces.addItem(menuItem("Review Unknown Faces", #selector(reviewUnknownFaces(_:))))
            faces.addItem(NSMenuItem.separator())
            faces.addItem(menuItem("Goodbye Drill", #selector(goodbyeDrillSelection(_:))))
            addSub(faces, "Teach Goodbye Drill", teachDrillMenu())                 // alpha.172: bad and good
            faces.addItem(menuItem("Add Bad Shots to a Training", #selector(teachGoodbyeDrill(_:))))
            addSub(m, "Faces", faces)
            if pics == 1 { m.addItem(menuItem("Find Similar Pictures", #selector(findSimilarPictures(_:)))) }      // P25
        }
        if !list.resultsMode {
            m.addItem(menuItem("New Folder with Selection (\(sel.count) Item\(sel.count == 1 ? "" : "s"))", #selector(newFolderWithSelection(_:))))
        }
        m.addItem(NSMenuItem.separator())
        m.addItem(menuItem(("Copy " + quoted).trimmingCharacters(in: .whitespaces), #selector(copy(_:))))
        if hasPartner {
            m.addItem(menuItem("Copy to Other Pane", #selector(copyToOtherPane(_:))))
            m.addItem(menuItem("Move to Other Pane", #selector(moveToOtherPane(_:))))
        }
        m.addItem(menuItem("Copy Path", #selector(copyPath(_:))))
        m.addItem(menuItem("Copy Info as Text", #selector(copyInfoAsText(_:))))
        m.addItem(menuItem("Copy Name", #selector(copyName(_:))))
        m.addItem(NSMenuItem.separator())
        m.addItem(colorLabelItem(sel))
        m.addItem(NSMenuItem.separator())
        if let e = one, e.kind != .directory, !e.ext.isEmpty {
            m.addItem(menuItem("Select All .\(e.ext) Files", #selector(selectAllOfKind(_:))))
        }
        if hasFolders {
            m.addItem(menuItem("Search in This Folder", #selector(searchHere(_:))))
            m.addItem(menuItem("Add to Sidebar", #selector(addToSidebar(_:))))
        }
        m.addItem(menuItem("Open in Terminal", #selector(openInTerminal(_:))))
        m.addItem(menuItem("Show in Finder", #selector(revealInFinder(_:))))
        return m
    }
}

/// Cancel button for the progress sheet: sets a flag the background work checks between items.
final class SheetCancelButton: NSButton {
    var flag: AtomicInt?

    @objc func pressed(_ sender: Any?) {
        flag?.value = 1
        title = "Stopping\u{2026}"
        isEnabled = false
    }
}
