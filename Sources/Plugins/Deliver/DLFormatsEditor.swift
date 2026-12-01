// DLFormatsEditor.swift - Deliver plugin (alpha.60): add, change, duplicate and remove export formats.
// A sheet over the Deliver window: the formats on the left, the chosen one's settings on the right
// (only the settings its kind uses). Done saves them (through PhotoLab); Cancel leaves them as they were.

import AppKit

final class DLFormatsEditor: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static var current: DLFormatsEditor?

    static func edit(_ formats: [DLFormat], current id: String, env: DLMacEnv, photoshopApp: String, over parent: NSWindow,
                     done: @escaping ([DLFormat], String) -> Void) {
        let e = DLFormatsEditor(formats, id: id, env: env, app: photoshopApp, done: done)
        DLFormatsEditor.current = e
        parent.beginSheet(e.sheet) { _ in DLFormatsEditor.current = nil }
    }

    private var list: [DLFormat]
    private var selectedID: String
    private let env: DLMacEnv
    private let app: String
    private let done: ([DLFormat], String) -> Void
    let sheet: NSWindow
    private let table = NSTableView()
    private var loading = false
    private static var actionSets: [(String, [String])]? = nil

    // the form
    private let nameField = NSTextField(string: "")
    private let kindPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let suffixField = NSTextField(string: "")
    private let colorPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let qualityPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let bitsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let longField = NSTextField(string: "")
    private let layersPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let actionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let actionNote = NSTextField(labelWithString: "")
    private let compatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let previewPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fastLoad = NSButton(checkboxWithTitle: "Embed fast load data", target: nil, action: nil)
    private let flattenConvert = NSButton(checkboxWithTitle: "Flatten Image to Preserve Appearance", target: nil, action: nil)
    private let replacesField = NSTextField(string: "")
    private let example = NSTextField(labelWithString: "")
    private var rows: [String: NSView] = [:]
    private var removeButton: NSButton!

    private init(_ formats: [DLFormat], id: String, env: DLMacEnv, app: String, done: @escaping ([DLFormat], String) -> Void) {
        list = formats
        selectedID = id
        self.env = env
        self.app = app
        self.done = done
        sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 470), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        sheet.appearance = ThemeManager.shared.appearance
        build()
        table.reloadData()
        let i = list.firstIndex { $0.id == id } ?? 0
        table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        fill()
    }

    // MARK: building

    private func pairRow(_ key: String, _ title: String, _ control: NSView) -> NSView {
        let l = NSTextField(labelWithString: title)
        l.alignment = .right
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: 118).isActive = true
        let s = NSStackView(views: [l, control])
        s.orientation = .horizontal
        s.spacing = 8
        s.alignment = .centerY
        rows[key] = s
        return s
    }

    private func build() {
        guard let content = sheet.contentView else { return }
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        let ts = NSScrollView()
        ts.documentView = table
        ts.hasVerticalScroller = true
        ts.borderType = .bezelBorder
        let add = NSButton(title: "+", target: self, action: #selector(addFormat(_:)))
        add.toolTip = "A new format (a JPG to start with; choose its kind on the right)"
        removeButton = NSButton(title: "\u{2212}", target: self, action: #selector(removeFormat(_:)))
        removeButton.toolTip = "Remove the selected format"
        let dup = NSButton(title: "Duplicate", target: self, action: #selector(duplicate(_:)))
        let restore = NSButton(title: "Restore Built-in", target: self, action: #selector(restore(_:)))
        restore.toolTip = "Put back any of the seven built-in formats that were removed or changed (your own formats stay)"
        for b in [add, removeButton!, dup, restore] { b.bezelStyle = .rounded }
        let tableButtons = NSStackView(views: [add, removeButton, dup])
        tableButtons.spacing = 6

        kindPopup.addItems(withTitles: ["DNG (Adobe DNG Converter)", "JPG (Photoshop)", "PSD (Photoshop)"])
        colorPopup.addItems(withTitles: ["sRGB", "Adobe RGB (1998)", "Keep (as opened / as the action leaves it)"])
        qualityPopup.addItems(withTitles: (0...12).reversed().map { String($0) })
        bitsPopup.addItems(withTitles: ["16-bit", "8-bit", "Keep"])
        layersPopup.addItems(withTitles: ["Flatten", "Keep layers", "Raw as a smart object (layers kept)"])
        compatPopup.addItems(withTitles: DLFormat.compatibilities.map { $0.1 })
        previewPopup.addItems(withTitles: ["Full size", "Medium size", "None"])
        for p in [kindPopup, colorPopup, qualityPopup, bitsPopup, layersPopup, actionPopup, compatPopup, previewPopup] {
            p.target = self; p.action = #selector(changed(_:))
        }
        fastLoad.target = self; fastLoad.action = #selector(changed(_:))
        flattenConvert.target = self; flattenConvert.action = #selector(changed(_:))
        flattenConvert.toolTip = "Photoshop's Convert to Profile option: layers are merged so the colours look the same after the conversion"
        replacesField.placeholderString = "none"
        replacesField.toolTip = "If a picture's name ends with this, it is taken off before the name ending above is added (PSD_Flat: Shot_Layer.psd \u{2192} Shot_Flat.psd)"
        replacesField.widthAnchor.constraint(equalToConstant: 140).isActive = true
        for f in [nameField, suffixField, longField, replacesField] {
            f.delegate = self
            f.translatesAutoresizingMaskIntoConstraints = false
        }
        nameField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        suffixField.widthAnchor.constraint(equalToConstant: 140).isActive = true
        longField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        suffixField.placeholderString = "none"
        longField.placeholderString = "full size"
        longField.toolTip = "Pixels on the long side; empty or 0 = full size. A smaller picture is never enlarged."
        actionPopup.translatesAutoresizingMaskIntoConstraints = false
        actionPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let loadActions = NSButton(title: "Load from Photoshop", target: self, action: #selector(loadActions(_:)))
        loadActions.bezelStyle = .rounded
        loadActions.toolTip = "Ask Photoshop for the actions in its Actions panel (Photoshop opens if it isn't running)"
        actionNote.font = NSFont.systemFont(ofSize: 11)
        actionNote.textColor = NSColor.secondaryLabelColor
        let longRow = NSStackView(views: [longField, NSTextField(labelWithString: "px long side")])
        longRow.spacing = 6
        let actRow = NSStackView(views: [actionPopup, loadActions])
        actRow.spacing = 6
        example.font = NSFont.systemFont(ofSize: 11)
        example.textColor = NSColor.secondaryLabelColor

        let form = NSStackView(views: [
            pairRow("name", "Name:", nameField), pairRow("kind", "Kind:", kindPopup), pairRow("suffix", "Name ending:", suffixField),
            pairRow("replaces", "Replaces ending:", replacesField),
            pairRow("color", "Colour space:", colorPopup), pairRow("flattenConvert", "", flattenConvert), pairRow("quality", "JPG quality:", qualityPopup), pairRow("bits", "Bit depth:", bitsPopup),
            pairRow("long", "Resize:", longRow), pairRow("layers", "Layers:", layersPopup), pairRow("action", "Action first:", actRow),
            pairRow("actionNote", "", actionNote),
            pairRow("compat", "Compatibility:", compatPopup), pairRow("preview", "JPEG preview:", previewPopup), pairRow("fast", "", fastLoad),
            pairRow("example", "Example:", example)])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: "Done", target: self, action: #selector(finish(_:)))
        ok.keyEquivalent = "\r"
        for b in [cancel, ok] { b.bezelStyle = .rounded }
        for v in [ts, tableButtons, restore, form, cancel, ok] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            ts.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            ts.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            ts.widthAnchor.constraint(equalToConstant: 190),
            ts.bottomAnchor.constraint(equalTo: tableButtons.topAnchor, constant: -8),
            tableButtons.leadingAnchor.constraint(equalTo: ts.leadingAnchor),
            tableButtons.bottomAnchor.constraint(equalTo: restore.topAnchor, constant: -6),
            restore.leadingAnchor.constraint(equalTo: ts.leadingAnchor),
            restore.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            form.leadingAnchor.constraint(equalTo: ts.trailingAnchor, constant: 16),
            form.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            ok.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            ok.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            cancel.trailingAnchor.constraint(equalTo: ok.leadingAnchor, constant: -8),
            cancel.centerYAnchor.constraint(equalTo: ok.centerYAnchor),
        ])
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { return list.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = NSTextField(labelWithString: list[row].name)
        t.lineBreakMode = .byTruncatingTail
        return t
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let r = table.selectedRow
        if r >= 0, r < list.count { selectedID = list[r].id }
        fill()
    }

    private var index: Int? { return list.firstIndex { $0.id == selectedID } }

    // MARK: the form

    private func fill() {
        guard let i = index else { return }
        loading = true
        let f = list[i]
        nameField.stringValue = f.name
        kindPopup.selectItem(at: f.kind == .dng ? 0 : (f.kind == .jpg ? 1 : 2))
        suffixField.stringValue = f.suffix
        colorPopup.selectItem(at: f.colorSpace == "sRGB" ? 0 : (f.colorSpace == "AdobeRGB" ? 1 : 2))
        qualityPopup.selectItem(withTitle: String(f.quality))
        bitsPopup.selectItem(at: f.bits == 16 ? 0 : (f.bits == 8 ? 1 : 2))
        longField.stringValue = f.longSide > 0 ? String(f.longSide) : ""
        layersPopup.selectItem(at: f.smartObject ? 2 : (f.flatten ? 0 : 1))
        fillActions(f)
        compatPopup.selectItem(at: DLFormat.compatibilities.firstIndex { $0.0 == f.compatibility } ?? 5)
        previewPopup.selectItem(at: f.preview == "full" ? 0 : (f.preview == "medium" ? 1 : 2))
        fastLoad.state = f.fastLoad ? .on : .off
        flattenConvert.state = f.flattenOnConvert ? .on : .off
        replacesField.stringValue = f.replaces
        loading = false
        showRows(f)
    }

    private func fillActions(_ f: DLFormat) {
        actionPopup.removeAllItems()
        actionPopup.addItem(withTitle: "None")
        actionPopup.lastItem?.representedObject = ["", ""]
        var found = f.actionName.isEmpty
        for (set, actions) in DLFormatsEditor.actionSets ?? [] {
            for a in actions {
                actionPopup.addItem(withTitle: "\(set) \u{25B8} \(a)")
                actionPopup.lastItem?.representedObject = [set, a]
                if set == f.actionSet && a == f.actionName { actionPopup.select(actionPopup.lastItem); found = true }
            }
        }
        if !found {
            // Kept as chosen even before Photoshop's list is loaded.
            actionPopup.addItem(withTitle: "\(f.actionSet) \u{25B8} \(f.actionName)")
            actionPopup.lastItem?.representedObject = [f.actionSet, f.actionName]
            actionPopup.select(actionPopup.lastItem)
        }
        if f.actionName.isEmpty { actionPopup.selectItem(at: 0) }
        actionNote.stringValue = DLFormatsEditor.actionSets == nil
            ? "Played on each picture before the rest (e.g. your CMYK action). Load from Photoshop to list your actions."
            : "Played on each picture before the colour space, size and saving."
    }

    private func showRows(_ f: DLFormat) {
        let dng = f.kind == .dng, jpg = f.kind == .jpg, psd = f.kind == .psd
        rows["color"]?.isHidden = dng
        rows["flattenConvert"]?.isHidden = dng || f.colorSpace == "keep"
        rows["quality"]?.isHidden = !jpg
        rows["bits"]?.isHidden = !psd
        rows["long"]?.isHidden = dng
        rows["layers"]?.isHidden = !psd
        rows["action"]?.isHidden = dng
        rows["actionNote"]?.isHidden = dng
        rows["compat"]?.isHidden = !dng
        rows["preview"]?.isHidden = !dng
        rows["fast"]?.isHidden = !dng
        let sample = f.replaces.isEmpty ? "DSC_0001.NEF" : "DSC_0001\(f.replaces).psd"
        example.stringValue = "\(sample) \u{2192} \(DLPlan.outBase(sample, f))\(f.suffix).\(f.ext)" + (jpg ? " \u{00B7} always 8-bit" : "")
        removeButton.isEnabled = list.count > 1
    }

    @objc private func changed(_ sender: Any?) {
        guard !loading, let i = index else { return }
        var f = list[i]
        f.name = nameField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? f.name : nameField.stringValue.trimmingCharacters(in: .whitespaces)
        f.kind = [DLFormat.Kind.dng, .jpg, .psd][max(0, kindPopup.indexOfSelectedItem)]
        f.suffix = suffixField.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        f.colorSpace = ["sRGB", "AdobeRGB", "keep"][max(0, colorPopup.indexOfSelectedItem)]
        f.quality = Int(qualityPopup.titleOfSelectedItem ?? "12") ?? 12
        f.bits = [16, 8, 0][max(0, bitsPopup.indexOfSelectedItem)]
        f.longSide = max(0, min(30000, Int(longField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0))
        let l = max(0, layersPopup.indexOfSelectedItem)
        f.smartObject = l == 2
        f.flatten = l == 0
        if let a = actionPopup.selectedItem?.representedObject as? [String], a.count == 2 { f.actionSet = a[0]; f.actionName = a[1] }
        f.compatibility = DLFormat.compatibilities[max(0, compatPopup.indexOfSelectedItem)].0
        f.preview = ["full", "medium", "none"][max(0, previewPopup.indexOfSelectedItem)]
        f.fastLoad = fastLoad.state == .on
        f.flattenOnConvert = flattenConvert.state == .on
        f.replaces = replacesField.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if f.kind == .jpg { f.bits = 8; f.smartObject = false; f.flatten = true }
        list[i] = f
        table.reloadData(forRowIndexes: IndexSet(integer: i), columnIndexes: IndexSet(integer: 0))
        showRows(f)
    }

    func controlTextDidChange(_ obj: Notification) { changed(nil) }

    @objc private func loadActions(_ sender: Any?) {
        actionNote.stringValue = "Asking Photoshop\u{2026}"
        let env = self.env, app = self.app
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = env.actions(app: app)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let sets = r.sets { DLFormatsEditor.actionSets = sets }
                if let i = s.index { s.loading = true; s.fillActions(s.list[i]); s.loading = false }
                if let e = r.error { s.actionNote.stringValue = e }
                else if (r.sets ?? []).isEmpty { s.actionNote.stringValue = "Photoshop has no actions in its Actions panel." }
            }
        }
    }

    // MARK: buttons

    private func select(_ id: String) {
        selectedID = id
        table.reloadData()
        if let i = index { table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false); table.scrollRowToVisible(i) }
        fill()
    }

    private func freeName(_ base: String) -> String {
        var n = base, k = 2
        while list.contains(where: { $0.name.lowercased() == n.lowercased() }) { n = "\(base) \(k)"; k += 1 }
        return n
    }

    @objc private func addFormat(_ sender: Any?) {
        var f = DLFormat(id: UUID().uuidString, name: freeName("New format"), kind: .jpg)
        f.colorSpace = "sRGB"; f.quality = 12
        list.append(f)
        select(f.id)
        sheet.makeFirstResponder(nameField)
    }

    @objc private func duplicate(_ sender: Any?) {
        guard let i = index else { return }
        var f = list[i]
        f.id = UUID().uuidString
        f.name = freeName(f.name + " copy")
        list.insert(f, at: i + 1)
        select(f.id)
    }

    @objc private func removeFormat(_ sender: Any?) {
        guard let i = index, list.count > 1 else { return }
        let a = PluginAlert()
        a.messageText = "Remove the format \u{201C}\(list[i].name)\u{201D}?"
        a.informativeText = DLFormat.builtIn.contains(where: { $0.id == list[i].id }) ? "It is one of the built-in formats: Restore Built-in puts it back." : "This can\u{2019}t be undone once you click Done."
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        a.window.appearance = sheet.appearance
        guard a.runModal() == .alertFirstButtonReturn else { return }
        list.remove(at: i)
        select(list[min(i, list.count - 1)].id)
    }

    @objc private func restore(_ sender: Any?) {
        for b in DLFormat.builtIn {
            if let i = list.firstIndex(where: { $0.id == b.id }) { list[i] = b } else { list.append(b) }
        }
        // Built-in first, in their order; the user's own after.
        let ids = DLFormat.builtIn.map { $0.id }
        list = DLFormat.builtIn + list.filter { !ids.contains($0.id) }
        select(selectedID)
    }

    @objc private func cancel(_ sender: Any?) { sheet.sheetParent?.endSheet(sheet) }

    @objc private func finish(_ sender: Any?) {
        sheet.makeFirstResponder(nil)
        changed(nil)
        done(list, selectedID)
        sheet.sheetParent?.endSheet(sheet)
    }
}
