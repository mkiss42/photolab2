// FindReplaceWindow.swift
// 0.18: Find and Replace (Option-Command-F) - in file names or in picture metadata, over the selected
// items or a whole folder (optionally with everything in its subfolders). Works in list, thumbnail and
// Photography mode. Preview shows every change first (optional: Replace works it out itself); names go
// through the checked batch rename (all or nothing, folders inside folders safe), metadata through the
// checked metadata writer (copy, verify, swap). One Undo for the whole run, also for names + metadata.
// 0.18.2: names AND metadata in one go; the selection is the pane's selection at the moment you press
// Preview / Replace (not when the window opened); the texts and choices are remembered.
// alpha.127 (user): steps in order instead of one Find / Replace pair (FindReplace.swift): each file is read
// once, every step runs in memory, it is written once. A step can be a regular expression (off by default).
// Recipes: built-in ones (read-only; Save As makes an own copy) and own ones (per Mac; Export PhotoLab Data
// takes them along). Selecting a preview row shows what each step did to it. Return = Preview (a Return
// while typing a step must not change thousands of files).

import AppKit

final class FindReplaceWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private weak var pane: BrowserPane?
    /// The pane's selection and folder right now (the window stays open while you work in the pane).
    private var selected: [FileEntry] { return pane?.selection ?? [] }
    private var folder: String { return pane?.currentPath ?? NSHomeDirectory() }

    // Remembered between uses (and after Find quits).
    private static let d = UserDefaults.standard
    private static var lastTarget: Int { get { return d.object(forKey: "FindReplace.target") as? Int ?? 0 } set { d.set(newValue, forKey: "FindReplace.target") } }
    /// The steps in the window (before alpha.127: one Find / Replace pair, taken over as step 1).
    private static var lastSteps: [FindReplaceStep] {
        get {
            if d.object(forKey: "FindReplace.steps") == nil {
                return [FindReplaceStep(find: d.string(forKey: "FindReplace.find") ?? "", replaceWith: d.string(forKey: "FindReplace.replace") ?? "",
                                        caseSensitive: d.bool(forKey: "FindReplace.case"))]
            }
            let s = FindReplaceRecipes.decodeSteps(d.array(forKey: "FindReplace.steps"))
            return s.isEmpty ? [FindReplaceStep()] : s
        }
        set { d.set(FindReplaceRecipes.encodeSteps(newValue), forKey: "FindReplace.steps") }
    }
    private static var lastRecipe: String { get { return d.string(forKey: "FindReplace.recipe") ?? "" } set { d.set(newValue, forKey: "FindReplace.recipe") } }

    private let targetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var steps: [FindReplaceStep] = [FindReplaceStep()]
    /// The recipe the steps came from ("" = none).
    private var recipeName = ""
    private let stepsTable = NSTableView()
    /// The step row last typed in or ticked (a click into a field doesn't select its row).
    private var focusRow = -1
    private let recipePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var saveButton: NSButton!
    private var saveAsButton: NSButton!
    private var deleteButton: NSButton!
    private let recipeNote = NSTextField(labelWithString: "")
    private let traceView = NSTextView()
    private let scopePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let subfolders = NSButton(checkboxWithTitle: "Include subfolders", target: nil, action: nil)
    private let folderNames = NSButton(checkboxWithTitle: "Folder names too", target: nil, action: nil)
    private var fieldBoxes: [(MetaField, NSButton)] = []
    private var fieldsRow: NSStackView!
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private var previewButton: NSButton!
    private var replaceButton: NSButton!

    /// The preview: one row per change.
    private struct Row {
        let item: String
        let field: String
        let old: String
        let new: String
        let problem: String?
        /// The text after each step ([0] = as it is now).
        var trace: [String] = []
    }
    /// A worked-out set of changes (Preview shows it; Replace carries it out).
    private struct Plan {
        var rows: [Row] = []
        var names: [(path: String, newName: String)] = []
        var metas: [(image: String, change: MetaChange)] = []
        var summary = ""
        /// The steps that ran ("find -> replace"), for the per-step view.
        var stepLabels: [String] = []
        var isEmpty: Bool { return names.isEmpty && metas.isEmpty }
    }
    private var plan: Plan?
    private var previewToken = 0
    private var busy = false

    init(pane: BrowserPane) {
        self.pane = pane
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 740),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Find and Replace"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 700, height: 620)
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
        changed(nil)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: 100).isActive = true
        return l
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.spacing = 8
        r.alignment = .centerY
        return r
    }

    private func build() {
        guard let content = window?.contentView else { return }
        targetPopup.addItems(withTitles: ["File names", "Metadata (caption, keywords, ...)", "File names and metadata"])
        targetPopup.selectItem(at: max(0, min(2, FindReplaceWindow.lastTarget)))
        scopePopup.addItems(withTitles: ["Selected items", "Everything in the folder"])
        scopePopup.autoenablesItems = false
        scopePopup.selectItem(at: selected.isEmpty ? 1 : 0)
        steps = FindReplaceWindow.lastSteps
        recipeName = FindReplaceWindow.lastRecipe
        for c in [targetPopup, scopePopup] as [NSPopUpButton] {
            c.target = self
            c.action = #selector(changed(_:))
        }
        for c in [subfolders, folderNames] {
            c.target = self
            c.action = #selector(changed(_:))
        }
        // Metadata fields: all on by default.
        var cols: [NSStackView] = []
        var col: [NSView] = []
        for f in MetaField.textFields {
            let b = NSButton(checkboxWithTitle: f.fullLabel, target: self, action: #selector(changed(_:)))
            b.state = .on
            fieldBoxes.append((f, b))
            col.append(b)
            if col.count == 9 {
                let s = NSStackView(views: col); s.orientation = .vertical; s.alignment = .leading; s.spacing = 3
                cols.append(s); col = []
            }
        }
        if !col.isEmpty { let s = NSStackView(views: col); s.orientation = .vertical; s.alignment = .leading; s.spacing = 3; cols.append(s) }
        let allOn = NSButton(title: "All", target: self, action: #selector(allFields(_:)))
        let allOff = NSButton(title: "None", target: self, action: #selector(noFields(_:)))
        let allCol = NSStackView(views: [allOn, allOff]); allCol.orientation = .vertical; allCol.alignment = .leading
        fieldsRow = row([label("In fields:") as NSView] + (cols as [NSView]) + [allCol as NSView])
        fieldsRow.alignment = .top

        // Recipes
        recipePopup.target = self
        recipePopup.action = #selector(chooseRecipe(_:))
        saveButton = NSButton(title: "Save", target: self, action: #selector(saveRecipe(_:)))
        saveButton.toolTip = "Keep the steps in this recipe"
        saveAsButton = NSButton(title: "Save As\u{2026}", target: self, action: #selector(saveRecipeAs(_:)))
        saveAsButton.toolTip = "Keep the steps as a new recipe of your own (also to change a built-in one)"
        deleteButton = NSButton(title: "Delete", target: self, action: #selector(deleteRecipe(_:)))
        recipeNote.textColor = NSColor.secondaryLabelColor
        recipeNote.font = NSFont.systemFont(ofSize: 11)

        // Steps
        let scols: [(String, String, CGFloat)] = [("n", "", 24), ("sfind", "Find", 220), ("srepl", "Replace with", 200), ("sregex", "Regex", 46), ("scase", "Match case", 72)]
        for (id, t, w) in scols {
            let c = NSTableColumn(identifier: itemID(id))
            c.title = t
            c.width = w
            stepsTable.addTableColumn(c)
        }
        stepsTable.rowHeight = 24
        stepsTable.dataSource = self
        stepsTable.delegate = self
        stepsTable.headerView?.toolTip = "The steps run in order on every text; each one sees what the one before left."
        let stepsScroll = NSScrollView()
        stepsScroll.documentView = stepsTable
        stepsScroll.hasVerticalScroller = true
        stepsScroll.borderType = .bezelBorder
        stepsScroll.translatesAutoresizingMaskIntoConstraints = false
        stepsScroll.widthAnchor.constraint(equalToConstant: 600).isActive = true
        stepsScroll.heightAnchor.constraint(equalToConstant: 132).isActive = true
        func small(_ t: String, _ a: Selector, _ tip: String) -> NSButton {
            let b = NSButton(title: t, target: self, action: a)
            b.toolTip = tip
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            return b
        }
        // alpha.165 (user): variables in Find and Replace with, worked out for each file - the button types one
        // into the step being edited.
        let vars = VariablesMenu.button(title: "{ }")
        vars.toolTip = "Variables in a step's Find or Replace with are worked out for each file: {datesort}, {suppcat2}, {featuredorg:0,3:UC} (first 3 letters, uppercase)... In a regular expression a variable's value is matched literally. Click into Find or Replace with first."
        let stepButtons = NSStackView(views: [small("+", #selector(addStep(_:)), "Add a step after the chosen one"),
                                              small("\u{2212}", #selector(removeStep(_:)), "Remove the chosen step"),
                                              small("\u{2191}", #selector(moveStepUp(_:)), "Move the chosen step up"),
                                              small("\u{2193}", #selector(moveStepDown(_:)), "Move the chosen step down"), vars])
        stepButtons.orientation = .vertical
        stepButtons.spacing = 4
        stepButtons.alignment = .leading
        let stepsRow = row([label("Steps:"), stepsScroll, stepButtons])
        stepsRow.alignment = .top

        let tcols: [(String, String, CGFloat)] = [("item", "Item", 200), ("field", "Field", 110), ("old", "Now", 190), ("new", "Becomes", 190)]
        for (id, t, w) in tcols {
            let c = NSTableColumn(identifier: itemID(id))
            c.title = t
            c.width = w
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        // What each step did to the preview's chosen row.
        traceView.frame = NSRect(x: 0, y: 0, width: 760, height: 96)
        traceView.minSize = NSSize(width: 0, height: 0)
        traceView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        traceView.textContainer?.widthTracksTextView = true
        traceView.isEditable = false
        traceView.isSelectable = true
        traceView.font = NSFont.systemFont(ofSize: 11)
        traceView.textContainerInset = NSSize(width: 4, height: 3)
        traceView.isVerticallyResizable = true
        traceView.autoresizingMask = [.width]
        let traceScroll = NSScrollView()
        traceScroll.documentView = traceView
        traceScroll.hasVerticalScroller = true
        traceScroll.borderType = .bezelBorder
        traceScroll.translatesAutoresizingMaskIntoConstraints = false
        traceScroll.heightAnchor.constraint(equalToConstant: 96).isActive = true

        let close = NSButton(title: "Close", target: self, action: #selector(closeWindow(_:)))
        close.keyEquivalent = "\u{1b}"
        previewButton = NSButton(title: "Preview", target: self, action: #selector(preview(_:)))
        previewButton.keyEquivalent = "\r"
        replaceButton = NSButton(title: "Replace", target: self, action: #selector(replace(_:)))
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)
        let buttons = row([status, close, previewButton, replaceButton])

        let top = NSStackView(views: [row([label("Replace in:"), targetPopup]),
                                      row([label("Recipe:"), recipePopup, saveButton, saveAsButton, deleteButton, recipeNote]),
                                      stepsRow,
                                      row([label("Look at:"), scopePopup]),
                                      row([label(""), subfolders, folderNames]),
                                      fieldsRow])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 8
        for v in [top, scroll, traceScroll, buttons] as [NSView] {
            content.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: traceScroll.topAnchor, constant: -8),
            traceScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            traceScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            traceScroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        window?.initialFirstResponder = stepsTable
        refreshRecipes()
        stepsTable.reloadData()
        showTrace()
    }

    private var doNames: Bool { return targetPopup.indexOfSelectedItem != 1 }
    private var doMeta: Bool { return targetPopup.indexOfSelectedItem >= 1 }
    private var wholeFolder: Bool { return scopePopup.indexOfSelectedItem == 1 }

    private var query: FindReplaceQuery {
        var q = FindReplaceQuery()
        q.steps = steps
        q.fields = fieldBoxes.filter { $0.1.state == .on }.map { $0.0 }
        return q
    }

    /// The scope menu names what it means right now (the pane's selection and folder may have changed).
    private func refreshScope() {
        let n = selected.count
        scopePopup.item(at: 0)?.title = "The \(n) selected item\(n == 1 ? "" : "s")"
        scopePopup.item(at: 0)?.isEnabled = n > 0
        scopePopup.item(at: 1)?.title = "Everything in \u{201C}\(Paths.lastComponent(folder))\u{201D}"
        if n == 0 && scopePopup.indexOfSelectedItem == 0 { scopePopup.selectItem(at: 1) }
    }

    /// Anything changed: the old preview no longer applies.
    @objc private func changed(_ sender: Any?) {
        refreshScope()
        fieldsRow.isHidden = !doMeta
        folderNames.isHidden = !doNames
        subfolders.isEnabled = wholeFolder
        previewToken += 1
        plan = nil
        table.reloadData()
        showTrace()
        let q = query
        let ready = !busy && !q.isEmpty && q.problem == nil && (!doMeta || !q.fields.isEmpty)
        replaceButton.isEnabled = ready
        previewButton.isEnabled = ready
        FindReplaceWindow.lastSteps = steps
        FindReplaceWindow.lastRecipe = recipeName
        FindReplaceWindow.lastTarget = targetPopup.indexOfSelectedItem
        refreshRecipeButtons()
        if !busy {
            if let p = q.problem {
                status.stringValue = p
                status.textColor = NSColor.systemRed
            } else {
                status.stringValue = q.isEmpty ? "Type the text to find in a step." : "Preview (Return) shows every change first; Replace does it now."
                status.textColor = NSColor.secondaryLabelColor
            }
        }
    }

    // MARK: Steps

    /// The step chosen for -, up and down: the selected row, else the one last typed in.
    private var chosenStep: Int {
        let r = stepsTable.selectedRow >= 0 ? stepsTable.selectedRow : focusRow
        return r >= 0 && r < steps.count ? r : steps.count - 1
    }

    private func reloadSteps(select: Int) {
        window?.makeFirstResponder(nil)
        stepsTable.reloadData()
        if select >= 0 && select < steps.count {
            stepsTable.selectRowIndexes(IndexSet(integer: select), byExtendingSelection: false)
            stepsTable.scrollRowToVisible(select)
            focusRow = select
        }
        changed(nil)
    }

    @objc private func addStep(_ sender: Any?) {
        let at = min(steps.count, chosenStep + 1)
        steps.insert(FindReplaceStep(), at: at)
        reloadSteps(select: at)
        // Straight into the new step's Find field.
        if let f = stepsTable.view(atColumn: 1, row: at, makeIfNecessary: true) as? NSTextField { window?.makeFirstResponder(f) }
    }

    @objc private func removeStep(_ sender: Any?) {
        let r = chosenStep
        if steps.count <= 1 { steps = [FindReplaceStep()] } else { steps.remove(at: r) }
        reloadSteps(select: min(r, steps.count - 1))
    }

    @objc private func moveStepUp(_ sender: Any?) {
        let r = chosenStep
        guard r > 0 else { NSSound.beep(); return }
        steps.swapAt(r, r - 1)
        reloadSteps(select: r - 1)
    }

    @objc private func moveStepDown(_ sender: Any?) {
        let r = chosenStep
        guard r + 1 < steps.count else { NSSound.beep(); return }
        steps.swapAt(r, r + 1)
        reloadSteps(select: r + 1)
    }

    @objc private func stepTicked(_ sender: NSButton) {
        let r = sender.tag
        guard r >= 0 && r < steps.count else { return }
        focusRow = r
        if sender.identifier?.rawValue == "sregex" {
            steps[r].regex = sender.state == .on
            stepsTable.reloadData(forRowIndexes: IndexSet(integer: r), columnIndexes: IndexSet([1, 2]))   // the fields' hints
        } else {
            steps[r].caseSensitive = sender.state == .on
        }
        changed(nil)
    }

    // MARK: Recipes

    private func recipe(named n: String) -> FindReplaceRecipe? {
        if n.isEmpty { return nil }
        return (FindReplaceRecipes.builtIn + FindReplaceRecipes.own).first { $0.name == n }
    }

    /// The menu: no recipe, the built-in ones, then this Mac's own.
    private func refreshRecipes() {
        recipePopup.removeAllItems()
        let menu = recipePopup.menu ?? NSMenu()
        func add(_ title: String, _ name: String) {
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            it.representedObject = name
            menu.addItem(it)
        }
        add("No recipe", "")
        menu.addItem(NSMenuItem.separator())
        for r in FindReplaceRecipes.builtIn { add(r.name + "  (built-in)", r.name) }
        let own = FindReplaceRecipes.own
        if !own.isEmpty { menu.addItem(NSMenuItem.separator()) }
        for r in own { add(r.name, r.name) }
        if recipe(named: recipeName) == nil { recipeName = "" }
        let i = recipePopup.indexOfItem(withRepresentedObject: recipeName)
        recipePopup.selectItem(at: max(0, i))
        refreshRecipeButtons()
    }

    private func refreshRecipeButtons() {
        let r = recipe(named: recipeName)
        let edited = r != nil && r!.steps != steps
        saveButton?.isEnabled = r != nil && !r!.builtIn && edited
        deleteButton?.isEnabled = r != nil && !r!.builtIn
        saveAsButton?.isEnabled = !query.isEmpty
        if r == nil { recipeNote.stringValue = "" }
        else if edited { recipeNote.stringValue = r!.builtIn ? "changed \u{2013} Save As keeps it as your own" : "changed \u{2013} Save keeps it" }
        else { recipeNote.stringValue = r!.builtIn ? "built-in: Save As to change it" : "" }
    }

    @objc private func chooseRecipe(_ sender: Any?) {
        let n = recipePopup.selectedItem?.representedObject as? String ?? ""
        recipeName = n
        if let r = recipe(named: n) { steps = r.steps.isEmpty ? [FindReplaceStep()] : r.steps }
        App.log.info("Find and Replace: recipe chosen, \(steps.count) steps")
        reloadSteps(select: -1)
    }

    @objc private func saveRecipe(_ sender: Any?) {
        guard let r = recipe(named: recipeName), !r.builtIn else { return }
        var own = FindReplaceRecipes.own
        if let i = own.firstIndex(where: { $0.name == r.name }) { own[i].steps = steps }
        FindReplaceRecipes.own = own
        App.log.info("Find and Replace: recipe saved, \(steps.count) steps")
        refreshRecipes()
    }

    @objc private func saveRecipeAs(_ sender: Any?) {
        guard let w = window else { return }
        window?.makeFirstResponder(nil)
        let own = FindReplaceRecipes.own
        let start = recipe(named: recipeName).map { $0.builtIn ? "My " + $0.name : $0.name } ?? "My recipe"
        let a = NSAlert()
        a.messageText = "Save the steps as a recipe"
        a.informativeText = "Your recipes are kept on this Mac; File > Export PhotoLab Data takes them along."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        f.stringValue = FindReplaceRecipes.uniqueName(start, in: own)
        a.accessoryView = f
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        a.beginSheetModal(for: w) { [weak self] resp in
            guard let s = self, resp == .alertFirstButtonReturn else { return }
            let name = f.stringValue.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { NSSound.beep(); return }
            if FindReplaceRecipes.builtIn.contains(where: { $0.name.lowercased() == name.lowercased() }) {
                s.status.stringValue = "\u{201C}\(name)\u{201D} is a built-in recipe \u{2013} choose another name."
                s.status.textColor = NSColor.systemRed
                return
            }
            var list = FindReplaceRecipes.own
            if let i = list.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
                list[i] = FindReplaceRecipe(name: list[i].name, steps: s.steps)
                s.recipeName = list[i].name
            } else {
                list.append(FindReplaceRecipe(name: name, steps: s.steps))
                s.recipeName = name
            }
            FindReplaceRecipes.own = list
            App.log.info("Find and Replace: recipe saved as new, \(s.steps.count) steps")
            s.refreshRecipes()
            s.changed(nil)
        }
    }

    @objc private func deleteRecipe(_ sender: Any?) {
        guard let w = window, let r = recipe(named: recipeName), !r.builtIn else { return }
        let a = NSAlert()
        a.messageText = "Delete the recipe \u{201C}\(r.name)\u{201D}?"
        a.informativeText = "Its steps stay in the window until you change them. No files are changed."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: w) { [weak self] resp in
            guard let s = self, resp == .alertFirstButtonReturn else { return }
            FindReplaceRecipes.own = FindReplaceRecipes.own.filter { $0.name != r.name }
            s.recipeName = ""
            App.log.info("Find and Replace: recipe deleted")
            s.refreshRecipes()
            s.changed(nil)
        }
    }

    // MARK: Each step

    /// The preview's chosen row, step by step.
    private func showTrace() {
        let r = table.selectedRow
        guard let p = plan, r >= 0, r < p.rows.count, p.rows[r].trace.count > 1 else {
            traceView.string = plan == nil || (plan?.rows.isEmpty ?? true) ? "" : "Select a row above to see what each step did to it."
            return
        }
        let row = p.rows[r]
        var lines = ["\(row.item) \u{2013} \(row.field)", "Now:  \(row.trace[0])"]
        for i in 1..<row.trace.count {
            let lbl = i - 1 < p.stepLabels.count ? p.stepLabels[i - 1] : "step \(i)"
            let same = row.trace[i] == row.trace[i - 1]
            lines.append("\(i). \(lbl):  " + (same ? "(no change)" : row.trace[i]))
        }
        traceView.string = lines.joined(separator: "\n")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Back from the pane: the selection may be different now.
        if !busy { changed(nil) }
    }

    @objc private func allFields(_ sender: Any?) { for (_, b) in fieldBoxes { b.state = .on }; changed(nil) }
    @objc private func noFields(_ sender: Any?) { for (_, b) in fieldBoxes { b.state = .off }; changed(nil) }

    #if swift(>=4.2)
    func controlTextDidChange(_ obj: Notification) { stepTyped(obj) }
    #else
    override func controlTextDidChange(_ obj: Notification) { stepTyped(obj) }
    #endif

    /// A step's Find or Replace field typed in.
    private func stepTyped(_ obj: Notification) {
        if let f = obj.object as? NSTextField, f.tag >= 0, f.tag < steps.count {
            focusRow = f.tag
            switch f.identifier?.rawValue {
            case "sfind"?: steps[f.tag].find = f.stringValue
            case "srepl"?: steps[f.tag].replaceWith = f.stringValue
            default: break
            }
        }
        changed(nil)
    }

    @objc private func closeWindow(_ sender: Any?) { window?.performClose(nil) }

    /// alpha.94 (user): Esc closes the window, also while typing in the Find / Replace fields (the field
    /// editor takes Esc for itself, so the Close button's Esc key never saw it).
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) || commandSelector == #selector(NSResponder.complete(_:)) {
            closeWindow(nil)
            return true
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) { closeWindow(nil) }

    func windowWillClose(_ notification: Notification) {
        previewToken += 1
        if pane?.findReplace === self { pane?.findReplace = nil }
    }

    // MARK: Working out the changes

    /// The items to look at (files; folders only for names with "Folder names too").
    private static func gather(selected: [FileEntry], folder: String, whole: Bool, deep: Bool, folders: Bool)
        -> (paths: [String], folderSet: Set<String>, truncated: Bool) {
        var folderSet = Set<String>()
        if !whole {
            var paths: [String] = []
            for e in selected {
                let isFolder = e.isFolderLike && !KindCache.shared.isPackage(e)
                if isFolder {
                    if folders { paths.append(e.path); folderSet.insert(e.path) }
                    continue
                }
                // alpha.131: exactly the picked files; their groups are added by the caller when the view combines.
                paths.append(e.path)
            }
            return (paths, folderSet, false)
        }
        let r = FindReplace.collect(folder: folder, subfolders: deep, includeFolders: folders) { dir in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            var out: [(name: String, isFolder: Bool)] = []
            for n in names {
                let p = Paths.join(dir, n)
                var e: Int32 = 0
                guard let st = Sys.lstatInfo(p, &e) else { continue }
                if st.isSymlink { out.append((n, false)); continue }   // a link: its own name only, never followed
                let isDir = st.isDirectory && !KindCache.shared.isPackage(path: p, ext: Paths.fileExtension(n).lowercased())
                if isDir { folderSet.insert(p) }
                out.append((n, isDir))
            }
            return out
        }
        return (r.paths, folderSet, r.truncated)
    }

    /// Work out every change (in the background), then `then` on the main thread - unless anything was
    /// changed in the window meanwhile.
    private func makePlan(then: @escaping (Plan) -> Void) {
        let q = query
        if q.isEmpty || q.problem != nil || busy { return }
        previewToken += 1
        let token = previewToken
        let names = doNames, meta = doMeta, whole = wholeFolder, deep = subfolders.state == .on, folders = folderNames.state == .on
        let sel = selected, dir = folder
        let combined = pane?.combinesGroups ?? false   // alpha.131: the window behind decides
        if !whole && sel.isEmpty {
            status.stringValue = "Nothing is selected in the window behind. Select items, or choose \u{201C}Everything in the folder\u{201D}."
            return
        }
        busy = true
        previewButton.isEnabled = false
        replaceButton.isEnabled = false
        status.stringValue = whole ? "Looking through \u{201C}\(Paths.lastComponent(dir))\u{201D}\u{2026}" : "Looking\u{2026}"
        status.textColor = NSColor.secondaryLabelColor
        App.log.info("Find and Replace: \(q.active.count) steps, \(names ? "names" : "")\(names && meta ? "+" : "")\(meta ? "metadata" : "") in \(whole ? dir + (deep ? " +subfolders" : "") : "\(sel.count) selected")")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let g = FindReplaceWindow.gather(selected: sel, folder: dir, whole: whole, deep: deep, folders: folders && names)
            var listed: [String: [String]] = [:]
            func listing(_ d: String) -> [String] {
                if let c = listed[d] { return c }
                let n = (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []
                listed[d] = n
                return n
            }
            // alpha.131: a view that combines works on whole pictures (owner first): the owner's name and
            // metadata are worked out and its group follows; a view that separates: each file on its own.
            let groups = PictureGroups.operationGroups(g.paths.filter { !g.folderSet.contains($0) }, combined: combined, list: { listing($0) })
                + g.paths.filter { g.folderSet.contains($0) }.map { [$0] }
            var plan = Plan()
            plan.stepLabels = q.active.map { s in
                (s.regex ? "regex " : "") + "\u{201C}\(s.find)\u{201D} \u{2192} " + (s.replaceWith.isEmpty ? "(removed)" : "\u{201C}\(s.replaceWith)\u{201D}")
            }
            let runner = FindReplaceRunner(q)
            // alpha.165: steps with variables - every file gets its own steps (its details read once).
            var tmpl = MetaTemplate()
            tmpl.colorNames = Prefs.colorClassNames
            let render: (String, [String: Any], Int) -> FindReplaceRender = { path, rec, seq in
                { text, wrap in tmpl.render(text, rec: rec, path: path, seq: seq, wrap: wrap) }
            }
            var parts: [String] = []
            if meta {
                // Pictures only; each one's CURRENT set (its own metadata or its sidecar, whichever is newer).
                var pics: [String] = []
                var unsupported = 0
                var matesOf: [String: [String]] = [:]     // owner -> the group's other pictures (they get its change)
                for grp in groups where grp.count > 1 {
                    matesOf[grp[0]] = grp.dropFirst().filter { PhotoFormats.isImage(Paths.lastComponent($0)) && !PhotoFormats.isSidecar(Paths.lastComponent($0)) }
                }
                let owners = groups.compactMap { $0.first }.filter { !g.folderSet.contains($0) && PhotoFormats.isImage(Paths.lastComponent($0)) }
                for t in MetaPlan.targets(owners) {
                    if case .unsupported = t.kind {
                        if !PhotoFormats.isSidecar(Paths.lastComponent(t.image)) { unsupported += 1 }
                        continue
                    }
                    if !pics.contains(t.image) { pics.append(t.image) }
                }
                var recs: [String: [String: Any]] = [:]
                var tags = MetaPlan.readTags(for: MetaTarget(image: "", file: "", kind: .embedded(iptc: true)))
                for t in MetaTemplate.extraTags(q.variableTexts) where !tags.contains(t) { tags.append(t) }    // alpha.165
                var start = 0
                while start < pics.count {
                    if self?.previewToken != token { return }
                    let chunk = Array(pics[start..<min(pics.count, start + 96)])
                    let files = chunk.map { MetaPlan.currentFile(for: $0).file }
                    let got = App.ops.metadataTool?.read(tags, files: files) ?? [:]
                    for (img, f) in zip(chunk, files) { recs[img] = got[f] ?? [:] }
                    start += 96
                    let n = min(start, pics.count), total = pics.count
                    DispatchQueue.main.async {
                        guard let s = self, s.previewToken == token else { return }
                        s.status.stringValue = "Reading metadata: \(n)/\(total)\u{2026}"
                    }
                }
                var seqOf: [String: Int] = [:]
                for (i, p) in pics.enumerated() { seqOf[p] = i + 1 }
                tmpl.total = pics.count
                for it in FindReplace.metadataPlan(records: recs, order: pics, query: q,
                                                   render: { img, rec in render(img, rec, seqOf[img] ?? 1) }) {
                    for f in it.fields {
                        plan.rows.append(Row(item: FindReplaceWindow.shortPath(it.image, under: dir), field: f.field.fullLabel, old: f.old, new: f.new,
                                             problem: nil, trace: f.trace))
                    }
                    plan.metas.append((it.image, it.change))
                    for m in matesOf[it.image] ?? [] { plan.metas.append((m, it.change)) }
                }
                var t = "\(plan.metas.count) picture\(plan.metas.count == 1 ? "" : "s")' metadata (of \(pics.count) read)"
                if unsupported > 0 { t += ", \(unsupported) file\(unsupported == 1 ? "" : "s") PhotoLab doesn't write (PSD and others) left out" }
                if App.ops.metadataTool == nil { t = "metadata: ExifTool could not be started (Help > Run Photo Self-Test shows why)" }
                parts.append(t)
            }
            if names {
                // alpha.165: the owners' details, read once, when a step has variables (folders: their path only).
                var nameRecs: [String: [String: Any]] = [:]
                var nameSeq: [String: Int] = [:]
                var ownerOf: [String: String] = [:]      // a group's members follow its owner's values
                for grp in groups { if let o = grp.first { for m in grp { ownerOf[m] = o } } }
                if q.hasVariables {
                    let owners = groups.compactMap { $0.first }
                    for (i, p) in owners.enumerated() { nameSeq[p] = i + 1 }
                    let files = owners.filter { !g.folderSet.contains($0) }
                    DispatchQueue.main.async {
                        guard let s = self, s.previewToken == token else { return }
                        s.status.stringValue = "Reading the files\u{2019} details for the variables\u{2026}"
                    }
                    var start = 0
                    while start < files.count {
                        if self?.previewToken != token { return }
                        let chunk = Array(files[start..<min(files.count, start + 96)])
                        for (k, v) in TemplateReads.records(chunk, texts: q.variableTexts) { nameRecs[k] = v }
                        start += 96
                    }
                    tmpl.total = owners.count
                }
                let nameRender: ((String) -> FindReplaceRender)? = q.hasVariables
                    ? { p in let o = ownerOf[p] ?? p; return render(o, nameRecs[o] ?? [:], nameSeq[o] ?? 1) } : nil
                let np = FindReplace.namesPlan(groups: groups, isFolder: { g.folderSet.contains($0) }, query: q, existing: { d in listing(d) },
                                               render: nameRender)
                for it in np.items where !it.unchanged || it.problem != nil {
                    let base = FindReplace.nameParts(it.oldName, isFolder: g.folderSet.contains(it.path)).base
                    let r = nameRender.map { FindReplaceRunner(q, render: $0(it.path)) } ?? runner
                    plan.rows.append(Row(item: FindReplaceWindow.shortPath(it.path, under: dir), field: "Name", old: it.oldName,
                                         new: it.newName, problem: it.problem, trace: r.traceText(base)))
                    if it.problem == nil { plan.names.append((it.path, it.newName)) }
                }
                let problems = np.items.filter { $0.problem != nil }.count
                var t = "\(plan.names.count) name\(plan.names.count == 1 ? "" : "s") (of \(g.paths.count) looked at)"
                if problems > 0 { t += ", \(problems) can't (red) and will be left as they are" }
                parts.append(t)
            }
            plan.summary = "Will change: " + parts.joined(separator: " \u{00B7} ")
            if g.truncated { plan.summary += " \u{00B7} stopped at \(g.paths.count) items" }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.busy = false
                guard s.previewToken == token else { s.changed(nil); return }
                s.previewButton.isEnabled = true
                s.replaceButton.isEnabled = true
                then(plan)
            }
        }
    }

    @objc private func preview(_ sender: Any?) {
        makePlan { [weak self] p in
            guard let s = self else { return }
            s.plan = p
            s.table.reloadData()
            if !p.rows.isEmpty { s.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            s.showTrace()
            s.status.stringValue = p.rows.isEmpty ? "Nothing found \u{2013} nothing would change." : p.summary
            s.status.textColor = NSColor.secondaryLabelColor
            s.replaceButton.isEnabled = !p.isEmpty
        }
    }

    private static func shortPath(_ p: String, under dir: String) -> String {
        if p.hasPrefix(dir + "/") { return String(p.dropFirst(dir.count + 1)) }
        return Paths.lastComponent(p)
    }

    // MARK: Replace

    /// Carries out the previewed changes, or - without a preview - works them out and carries them out.
    @objc private func replace(_ sender: Any?) {
        if busy { return }
        if let p = plan {
            run(p)
        } else {
            makePlan { [weak self] p in
                guard let s = self else { return }
                if p.isEmpty {
                    s.plan = p
                    s.table.reloadData()
                    s.status.stringValue = "Nothing found \u{2013} nothing was changed."
                    return
                }
                s.run(p)
            }
        }
    }

    /// Metadata first (on the pictures' present names), then the names; one Undo for both.
    private func run(_ p: Plan) {
        guard let pane = pane, !p.isEmpty else { return }
        busy = true
        previewButton.isEnabled = false
        replaceButton.isEnabled = false
        plan = p
        table.reloadData()
        func renames(_ metaUndo: UndoRecord?, _ metaReport: BatchReport?) {
            if p.names.isEmpty {
                if let u = metaUndo { pane.registerUndo(u) }
                finished(renamed: 0, meta: metaReport, failure: nil)
                return
            }
            if Lockdown.refuses(.rename) {
                if let u = metaUndo { pane.registerUndo(u) }
                finished(renamed: 0, meta: metaReport, failure: nil)
                return
            }
            status.stringValue = "Renaming \(p.names.count) items\u{2026}"
            let work = p.names
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var pairs: [(from: String, to: String)] = []
                var rec: UndoRecord?
                var failure: Error?
                do { let r = try App.ops.renameNested(work); pairs = r.0; rec = r.1 } catch { failure = error }
                DispatchQueue.main.async {
                    var parts: [UndoRecord] = []
                    if let u = metaUndo { parts.append(u) }
                    if let r = rec { parts.append(r) }
                    if parts.count == 1 { pane.registerUndo(parts[0]) }
                    if parts.count > 1 { pane.registerUndo(.group(parts, label: "Find and Replace")) }
                    if let e = failure {
                        pane.showFailure("Find and Replace did not rename anything \u{2014} every item kept its name", e)
                    } else {
                        App.log.info("Find and Replace: \(pairs.count) items renamed")
                    }
                    pane.refreshList(select: pairs.map { $0.to }.filter { Paths.parent($0) == pane.currentPath })
                    self?.finished(renamed: pairs.count, meta: metaReport, failure: failure)
                }
            }
        }
        if p.metas.isEmpty {
            renames(nil, nil)
        } else {
            status.stringValue = "Writing \(p.metas.count) pictures\u{2026}"
            pane.applyMetadata(items: p.metas, title: "Find and Replace", progress: { [weak self] n, total in
                self?.status.stringValue = "Metadata: \(n)/\(total) written and checked\u{2026}"
            }, registerUndo: false, done: { r in renames(r.undo, r) })
            if App.ops.metadataTool == nil { busy = false; changed(nil) }
        }
    }

    private func finished(renamed: Int, meta: BatchReport?, failure: Error?) {
        busy = false
        var parts: [String] = []
        if let r = meta {
            var t = "\(r.done.count) file\(r.done.count == 1 ? "" : "s") written and checked"
            if !r.failed.isEmpty { t += ", \(r.failed.count) failed" }
            if r.cancelled { t += " (stopped)" }
            parts.append(t)
        }
        if doNames { parts.append(failure == nil ? "\(renamed) renamed" : "nothing renamed") }
        let summary = parts.joined(separator: " \u{00B7} ")
        // Ready for the next one, on the pane's selection as it is now.
        changed(nil)
        status.stringValue = "Done: " + summary + ". Edit > Undo puts it all back."
        status.textColor = (meta?.failed.isEmpty ?? true) && failure == nil ? NSColor.secondaryLabelColor : NSColor.systemRed
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === stepsTable { return steps.count }
        return plan?.rows.count ?? 0
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let t = notification.object as? NSTableView else { return }
        if t === stepsTable { if t.selectedRow >= 0 { focusRow = t.selectedRow } } else { showTrace() }
    }

    /// A step's row: number, Find, Replace with, Regex, Match case.
    private func stepCell(_ id: String, _ row: Int) -> NSView? {
        let s = steps[row]
        switch id {
        case "n":
            let l = NSTextField(labelWithString: "\(row + 1)")
            l.alignment = .right
            l.textColor = NSColor.secondaryLabelColor
            return l
        case "sfind", "srepl":
            let f = NSTextField(string: id == "sfind" ? s.find : s.replaceWith)
            f.identifier = NSUserInterfaceItemIdentifier(id)
            f.tag = row
            f.delegate = self
            f.font = NSFont.systemFont(ofSize: 12)
            f.placeholderString = id == "sfind" ? (s.regex ? "regular expression" : "text to find") : (s.regex ? "empty = remove ($1 = first group)" : "empty = remove the text")
            f.lineBreakMode = .byTruncatingTail
            f.cell?.isScrollable = true
            return f
        default:
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(stepTicked(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(id)
            b.tag = row
            b.state = (id == "sregex" ? s.regex : s.caseSensitive) ? .on : .off
            b.toolTip = id == "sregex" ? "A regular expression (for those who know them) \u{2013} off: plain text" : "Upper and lower case must match"
            return b
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === stepsTable {
            guard let col = tableColumn, row < steps.count else { return nil }
            return stepCell(col.identifier.rawValue, row)
        }
        guard let col = tableColumn, let rows = plan?.rows, row < rows.count else { return nil }
        let r = rows[row]
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingMiddle
        switch col.identifier.rawValue {
        case "item": f.stringValue = r.item; f.toolTip = r.item
        case "field": f.stringValue = r.field
        case "old": f.stringValue = r.old; f.toolTip = r.old
        default:
            f.stringValue = r.problem.map { "\u{2715} " + $0 } ?? r.new
            f.toolTip = r.problem ?? r.new
            f.textColor = r.problem != nil ? NSColor.systemRed : NSColor.labelColor
        }
        return f
    }
}

extension BrowserPane {
    /// File > Find and Replace... (Option-Command-F).
    @objc func findAndReplace(_ sender: Any?) {
        if isFTP { NSSound.beep(); return }
        if list.resultsMode && !subfoldersOn {
            showMessage("Find and Replace works in a folder", "Leave the search results first (Esc), then open the folder to work in.", style: .informational)
            return
        }
        if let w = findReplace {
            w.showWindow(nil)   // already open: bring it forward (it follows the selection)
            return
        }
        let w = FindReplaceWindow(pane: self)
        findReplace = w
        w.showWindow(nil)
    }
}
