// OpenWithSettings.swift - alpha.136 (user): which app opens which kind of document, as Finder's Get Info >
// Open with > Change All sets it. Settings > Open With lists the usual photo, layout and office types (and any the
// user adds by extension); Get Info has the same choice for the file's own type. It is macOS's own setting
// (Launch Services), so Finder, the Dock and every app - PhotoLab's double-click too - follow it. Preferences only:
// no file is changed (the one-file-only choice in Finder's Get Info is written into the file, so PhotoLab does
// not offer it).

import AppKit
import CoreServices

enum OpenWithTypes {
    /// The types listed in Settings: a name and its extensions (one row each).
    static let builtIn: [(name: String, exts: [String])] = [
        ("JPEG", ["jpg", "jpeg"]), ("PNG", ["png"]), ("TIFF", ["tif", "tiff"]), ("HEIC", ["heic"]), ("GIF", ["gif"]),
        ("Photoshop", ["psd"]), ("Photoshop large document", ["psb"]), ("Nikon RAW", ["nef"]), ("Canon RAW", ["cr2", "cr3"]),
        ("Sony RAW", ["arw"]), ("Fujifilm RAW", ["raf"]), ("Olympus RAW", ["orf"]), ("Panasonic RAW", ["rw2"]),
        ("Adobe DNG", ["dng"]), ("XMP sidecar", ["xmp"]), ("PDF", ["pdf"]), ("InDesign document", ["indd"]),
        ("InDesign IDML", ["idml"]), ("QuickTime movie", ["mov"]), ("MPEG-4 video", ["mp4"]), ("Plain text", ["txt"]),
        ("CSV", ["csv"]), ("Word document", ["docx", "doc"]), ("Excel workbook", ["xlsx", "xls"]), ("ZIP archive", ["zip"]),
    ]
    static let extraKey = "openWithExtraTypes"

    /// Extensions the user added in Settings (lower case, no dot).
    static var extras: [String] {
        get { return UserDefaults.standard.stringArray(forKey: extraKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: extraKey) }
    }

    /// A clean extension from what was typed (".JPG" -> "jpg"), or nil.
    static func cleanExtension(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while t.hasPrefix(".") || t.hasPrefix("*") { t.removeFirst() }
        guard !t.isEmpty, t.count <= 16, t.unicodeScalars.allSatisfyCompat({ CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }) else { return nil }
        return t
    }

    /// The type identifier macOS uses for files ending in `ext` (from the name alone: no disk is read).
    static func uti(_ ext: String) -> String? {
        guard let u = UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, ext as CFString, nil)?.takeRetainedValue() else { return nil }
        return u as String
    }

    /// The type identifiers of a row (two extensions can share one).
    static func utis(_ exts: [String]) -> [String] {
        var out: [String] = []
        for e in exts { if let u = uti(e), !out.contains(u) { out.append(u) } }
        return out
    }

    /// The app that opens the type now (bundle identifier), or nil.
    static func defaultApp(_ uti: String) -> String? {
        guard let h = LSCopyDefaultRoleHandlerForContentType(uti as CFString, .all)?.takeRetainedValue() else { return nil }
        return h as String
    }

    /// The apps that say they can open the type (bundle identifiers), the current one first.
    static func handlers(_ uti: String) -> [String] {
        var out: [String] = []
        if let d = defaultApp(uti) { out.append(d) }
        if let all = LSCopyAllRoleHandlersForContentType(uti as CFString, .all)?.takeRetainedValue() as? [String] {
            for a in all where !out.contains(where: { $0.lowercased() == a.lowercased() }) { out.append(a) }
        }
        return out.filter { appURL($0) != nil }
    }

    static func appURL(_ bundleID: String) -> URL? { return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    static func appName(_ bundleID: String) -> String {
        guard let u = appURL(bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Makes `bundleID` the app for every type of the row. Returns the types that did not take.
    static func set(_ utis: [String], to bundleID: String) -> [String] {
        var failed: [String] = []
        for u in utis {
            let st = LSSetDefaultRoleHandlerForContentType(u as CFString, .all, bundleID as CFString)
            if st != noErr { failed.append(u) }
        }
        App.log.info("Open With: the default app of \(utis.count) document type(s) changed" + (failed.isEmpty ? "" : ", \(failed.count) refused"))
        return failed
    }
}

/// A popup of the apps that can open a type (icon and name), with Other... to pick any app. Choosing one makes it
/// macOS's default for the type, after asking when `confirm` is set (Get Info).
final class OpenWithPopup: NSObject {
    let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
    private(set) var utis: [String]
    let label: String
    var confirm = false
    var onChange: (() -> Void)?

    init(utis: [String], label: String) {
        self.utis = utis
        self.label = label
        super.init()
        popup.target = self
        popup.action = #selector(chosen(_:))
        reload()
    }

    func reload() {
        popup.removeAllItems()
        guard let first = utis.first else {
            popup.addItem(withTitle: "unknown type")
            popup.isEnabled = false
            return
        }
        let current = OpenWithTypes.defaultApp(first)
        let apps = OpenWithTypes.handlers(first)
        if apps.isEmpty { popup.addItem(withTitle: "No app set") }
        for a in apps {
            popup.addItem(withTitle: OpenWithTypes.appName(a))
            let item = popup.lastItem
            item?.representedObject = a
            if let u = OpenWithTypes.appURL(a) {
                let icon = NSWorkspace.shared.icon(forFile: u.path)
                icon.size = NSSize(width: 16, height: 16)
                item?.image = icon
            }
        }
        if let c = current, let i = apps.firstIndex(where: { $0.lowercased() == c.lowercased() }) { popup.selectItem(at: i) }
        popup.menu?.addItem(NSMenuItem.separator())
        popup.addItem(withTitle: "Other\u{2026}")
        popup.lastItem?.representedObject = "\u{0}other"
        popup.isEnabled = true
    }

    @objc private func chosen(_ sender: NSPopUpButton) {
        guard let rep = sender.selectedItem?.representedObject as? String else { reload(); return }
        var bid = rep
        if rep == "\u{0}other" {
            guard let path = FolderChooser.chooseFiles(title: "Open With", prompt: "Choose",
                                                       message: "The application that opens \(label) documents",
                                                       start: "/Applications", types: ["app"]).first,
                let b = Bundle(path: path)?.bundleIdentifier else { reload(); return }
            bid = b
        }
        if let cur = utis.first.flatMap({ OpenWithTypes.defaultApp($0) }), cur.lowercased() == bid.lowercased() { reload(); return }
        if confirm {
            let a = NSAlert()
            a.messageText = "Open all \(label) documents with \(OpenWithTypes.appName(bid))?"
            a.informativeText = "This is the same as Change All in Finder's Get Info: every document of this kind opens with it, from Finder, the Dock and PhotoLab. It can be changed back here or in Settings > Open With."
            a.addButton(withTitle: "Change All")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { reload(); return }
        }
        let failed = OpenWithTypes.set(utis, to: bid)
        if !failed.isEmpty {
            let a = NSAlert()
            a.messageText = "macOS did not take the change"
            a.informativeText = "\(label) documents still open as before. Nothing was changed."
            a.runModal()
        }
        reload()
        onChange?()
    }
}

/// Settings > Open With.
final class OpenWithSettingsController: NSObject {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 760))
    private let rows = NSStackView()
    private let extField = NSTextField(string: "")
    private var popups: [OpenWithPopup] = []

    override init() {
        super.init()
        let intro = NSTextField(wrappingLabelWithString: "Which app opens each kind of document - the same setting as Open with > Change All in Finder's Get Info (Get Info in PhotoLab has it too). It is macOS's own setting: Finder, the Dock, other apps and PhotoLab's double-click all follow it. No file is changed.")
        intro.widthAnchor.constraint(equalToConstant: 540).isActive = true
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        extField.placeholderString = "extension, e.g. cr3"
        extField.widthAnchor.constraint(equalToConstant: 160).isActive = true
        extField.target = self
        extField.action = #selector(addType(_:))
        let addButton = NSButton(title: "Add Type", target: self, action: #selector(addType(_:)))
        let addRow = NSStackView(views: [NSTextField(labelWithString: "Another kind of document:"), extField, addButton])
        addRow.orientation = .horizontal
        addRow.spacing = 8
        let stack = NSStackView(views: [intro, rows, addRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -20),
        ])
        refresh()
    }

    /// The rows again (the apps installed or the defaults may have changed since).
    func refresh() {
        for v in rows.arrangedSubviews { rows.removeArrangedSubview(v); v.removeFromSuperview() }
        popups.removeAll()
        let extras = OpenWithTypes.extras
        let list = OpenWithTypes.builtIn.map { (name: $0.name, exts: $0.exts, extra: false) }
            + extras.map { (name: "." + $0, exts: [$0], extra: true) }
        for t in list {
            let label = t.name + "  (" + t.exts.map { "." + $0 }.joined(separator: " ") + ")"
            let l = NSTextField(labelWithString: label)
            l.lineBreakMode = .byTruncatingTail
            l.widthAnchor.constraint(equalToConstant: 250).isActive = true
            let p = OpenWithPopup(utis: OpenWithTypes.utis(t.exts), label: t.name)
            p.popup.widthAnchor.constraint(equalToConstant: 260).isActive = true
            popups.append(p)
            var views: [NSView] = [l, p.popup]
            if t.extra {
                let rm = NSButton(title: "Remove", target: self, action: #selector(removeType(_:)))
                rm.identifier = NSUserInterfaceItemIdentifier(t.exts[0])
                rm.toolTip = "Take this type off the list (the app that opens it stays as it is)"
                views.append(rm)
            }
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.spacing = 10
            rows.addArrangedSubview(row)
        }
    }

    @objc private func addType(_ sender: Any?) {
        guard let e = OpenWithTypes.cleanExtension(extField.stringValue) else { NSSound.beep(); return }
        extField.stringValue = ""
        let known = OpenWithTypes.builtIn.flatMap { $0.exts } + OpenWithTypes.extras
        if !known.contains(e) { OpenWithTypes.extras = OpenWithTypes.extras + [e] }
        refresh()
    }

    @objc private func removeType(_ sender: NSButton) {
        guard let e = sender.identifier?.rawValue else { return }
        OpenWithTypes.extras = OpenWithTypes.extras.filter { $0 != e }
        refresh()
    }
}
