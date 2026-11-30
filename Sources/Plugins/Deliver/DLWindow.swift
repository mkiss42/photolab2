// DLWindow.swift - Deliver plugin (alpha.60): the drop window. Choose a format and an output folder
// (PhotoLab's own folder chooser), drop pictures from PhotoLab (or the Finder), or deliver PhotoLab's
// selection. Drops wait their turn; each runs with the format chosen when it was dropped.

import AppKit

final class DLDropView: NSView {
    var onDrop: (([String]) -> Void)?
    var title = "Drop pictures here" { didSet { needsDisplay = true } }
    var subtitle = "from PhotoLab or the Finder \u{2014} files or folders" { didSet { needsDisplay = true } }
    private var hot = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType"), NSPasteboard.PasteboardType(rawValue: "public.file-url")])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        path.lineWidth = 2
        path.setLineDash([7, 5], count: 2, phase: 0)
        (hot ? NSColor.keyboardFocusIndicatorColor : NSColor.tertiaryLabelColor).setStroke()
        if hot { NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.08).setFill(); path.fill() }
        path.stroke()
        let ta: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.labelColor]
        let sa: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        let t = title as NSString, s = subtitle as NSString
        let ts = t.size(withAttributes: ta), ss = s.size(withAttributes: sa)
        t.draw(at: NSPoint(x: (bounds.width - ts.width) / 2, y: bounds.midY + 2), withAttributes: ta)
        s.draw(at: NSPoint(x: (bounds.width - ss.width) / 2, y: bounds.midY - ss.height - 4), withAttributes: sa)
    }

    private func paths(_ info: NSDraggingInfo) -> [String] {
        let pb = info.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.map { $0.path }
        }
        return pb.propertyList(forType: NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType")) as? [String] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { hot = !paths(sender).isEmpty; return hot ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hot = false
        let p = paths(sender)
        if p.isEmpty { return false }
        onDrop?(p)
        return true
    }
}

final class DLWindow: NSWindowController, NSWindowDelegate {
    static var shared: DLWindow?
    static func show() {
        let c = shared ?? DLWindow()
        shared = c
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    let env = DLMacEnv()
    var settings = DLSettings.load()
    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let summary = NSTextField(labelWithString: "")
    private let folderLabel = NSTextField(labelWithString: "")
    private let drop = DLDropView(frame: .zero)
    private let progress = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "")
    private var stopButton: NSButton!
    private var selectionButton: NSButton!
    private let results = NSTextView()
    private let work = DispatchQueue(label: "photolab.deliver.work")
    private var pending = 0
    private let stopFlag = PluginAtomicInt()

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Deliver"
        w.minSize = NSSize(width: 480, height: 480)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        w.appearance = ThemeManager.shared.appearance
        build()
        refreshFormats()
        refreshFolder()
        w.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: 92).isActive = true
        return l
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 8
        s.alignment = .centerY
        return s
    }

    private func build() {
        guard let content = window?.contentView else { return }
        formatPopup.target = self
        formatPopup.action = #selector(formatChosen(_:))
        let edit = NSButton(title: "Edit Formats\u{2026}", target: self, action: #selector(editFormats(_:)))
        summary.font = NSFont.systemFont(ofSize: 11)
        summary.textColor = NSColor.secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let choose = NSButton(title: "Choose\u{2026}", target: self, action: #selector(chooseFolder(_:)))
        let show = NSButton(title: "Show", target: self, action: #selector(showFolder(_:)))
        show.toolTip = "Open the output folder in a PhotoLab window"
        selectionButton = NSButton(title: "Deliver PhotoLab\u{2019}s Selection", target: self, action: #selector(deliverSelection(_:)))
        stopButton = NSButton(title: "Stop", target: self, action: #selector(stop(_:)))
        stopButton.isEnabled = false
        for b in [edit, choose, show, selectionButton!, stopButton!] { b.bezelStyle = .rounded }
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.style = .bar
        status.font = NSFont.systemFont(ofSize: 12)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        drop.onDrop = { [weak self] paths in self?.deliver(paths) }
        results.isEditable = false
        results.font = NSFont.systemFont(ofSize: 11)
        results.textContainerInset = NSSize(width: 4, height: 4)
        let rs = NSScrollView()
        rs.documentView = results
        rs.hasVerticalScroller = true
        rs.borderType = .bezelBorder
        results.autoresizingMask = [.width]
        results.isVerticallyResizable = true
        results.textContainer?.widthTracksTextView = true

        let r1 = row([label("Format:"), formatPopup, edit])
        let r1b = row([label(""), summary])
        let r2 = row([label("Output folder:"), folderLabel, choose, show])
        let r4 = row([progress, stopButton])
        let views: [NSView] = [r1, r1b, r2, drop, selectionButton, r4, status, rs]
        for v in views { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        let m: CGFloat = 16
        NSLayoutConstraint.activate([
            r1.topAnchor.constraint(equalTo: content.topAnchor, constant: m),
            r1.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            r1.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -m),
            formatPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            r1b.topAnchor.constraint(equalTo: r1.bottomAnchor, constant: 4),
            r1b.leadingAnchor.constraint(equalTo: r1.leadingAnchor),
            r1b.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            r2.topAnchor.constraint(equalTo: r1b.bottomAnchor, constant: 12),
            r2.leadingAnchor.constraint(equalTo: r1.leadingAnchor),
            r2.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            drop.topAnchor.constraint(equalTo: r2.bottomAnchor, constant: 14),
            drop.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            drop.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            drop.heightAnchor.constraint(equalToConstant: 150),
            selectionButton.topAnchor.constraint(equalTo: drop.bottomAnchor, constant: 10),
            selectionButton.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            r4.topAnchor.constraint(equalTo: selectionButton.bottomAnchor, constant: 14),
            r4.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            r4.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            status.topAnchor.constraint(equalTo: r4.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            rs.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            rs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            rs.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            rs.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -m),
            rs.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        status.stringValue = "Choose a format and an output folder, then drop pictures."
    }

    // MARK: format and folder

    func refreshFormats() {
        formatPopup.removeAllItems()
        for f in settings.formats { formatPopup.addItem(withTitle: f.name) }
        if let i = settings.formats.firstIndex(where: { $0.id == settings.current }) { formatPopup.selectItem(at: i) }
        summary.stringValue = settings.format.summary + (settings.format.suffix.isEmpty ? " \u{00B7} same name" : " \u{00B7} name + \u{201C}\(settings.format.suffix)\u{201D}")
    }

    private func refreshFolder() {
        folderLabel.stringValue = settings.outputFolder.isEmpty ? "None chosen" : settings.outputFolder
        folderLabel.textColor = settings.outputFolder.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor
    }

    func save() {
        let text = settings.json, path = DLSettings.path
        DispatchQueue.global(qos: .utility).async {
            if PluginKit.shared.callAndWait("host.sharedText.write", ["path": path, "text": text], timeout: 60).result == nil {
                PluginKit.shared.log("W-DELIVER-2 the settings could not be saved", warn: true)
            }
        }
    }

    @objc private func formatChosen(_ sender: Any?) {
        let i = formatPopup.indexOfSelectedItem
        guard i >= 0, i < settings.formats.count else { return }
        settings.current = settings.formats[i].id
        refreshFormats()
        save()
    }

    @objc private func editFormats(_ sender: Any?) {
        guard let w = window else { return }
        DLFormatsEditor.edit(settings.formats, current: settings.current, env: env, photoshopApp: settings.photoshopApp, over: w) { [weak self] list, current in
            guard let s = self else { return }
            s.settings.formats = list
            s.settings.current = list.contains { $0.id == current } ? current : list[0].id
            s.refreshFormats()
            s.save()
        }
    }

    /// PhotoLab's own folder chooser. `then` gets the folder (main thread).
    private func askFolder(then: ((String) -> Void)? = nil) {
        let start = settings.outputFolder
        status.stringValue = "Choose the output folder in PhotoLab\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = PluginKit.shared.callAndWait("host.chooseFolder", ["title": "Output Folder", "prompt": "Deliver Here", "start": start], timeout: 3600)
            DispatchQueue.main.async {
                guard let s = self else { return }
                NSApp.activate(ignoringOtherApps: true)
                s.window?.makeKeyAndOrderFront(nil)
                if let p = r.result?["path"] as? String {
                    s.settings.outputFolder = p
                    s.refreshFolder()
                    s.save()
                    s.status.stringValue = "Output folder chosen."
                    then?(p)
                } else if r.result == nil {
                    s.status.stringValue = "PhotoLab could not show its folder chooser: " + (r.message ?? "no answer")
                } else {
                    s.status.stringValue = "No output folder chosen."
                }
            }
        }
    }

    @objc private func chooseFolder(_ sender: Any?) { askFolder() }

    @objc private func showFolder(_ sender: Any?) {
        let f = settings.outputFolder
        if f.isEmpty { askFolder(); return }
        PluginKit.shared.reveal(f, open: true)
    }

    // MARK: delivering

    @objc private func deliverSelection(_ sender: Any?) {
        status.stringValue = "Asking PhotoLab for its selection\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sel = PluginKit.shared.selection()
            DispatchQueue.main.async {
                guard let s = self else { return }
                if sel.items.isEmpty { s.status.stringValue = "Nothing is selected in the front PhotoLab window."; return }
                s.deliver(sel.items)
            }
        }
    }

    func deliver(_ dropped: [String]) {
        if settings.outputFolder.isEmpty {
            askFolder { [weak self] _ in self?.deliver(dropped) }
            return
        }
        let format = settings.format, outDir = settings.outputFolder, app = settings.photoshopApp
        pending += 1
        updateBusy()
        appendResult("\u{25B8} \(dropped.count) item\(dropped.count == 1 ? "" : "s") dropped \u{2192} \(format.name)" + (pending > 1 ? " (waiting for the one before)" : ""))
        work.async { [weak self] in self?.runDrop(dropped, format: format, outDir: outDir, app: app) }
    }

    private func runDrop(_ dropped: [String], format: DLFormat, outDir: String, app: String) {
        let fm = FileManager.default
        if stopFlag.value != 0 {
            DispatchQueue.main.async { self.pending -= 1; self.updateBusy(); self.appendResult("   stopped: nothing was delivered.") }
            return
        }
        func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
        let pics = DLPlan.pictures(dropped, isDir: isDir, list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] })
        var plan = DLPlan.make(pics, format: format, outDir: outDir, exists: { fm.fileExists(atPath: $0) })
        var replace = false
        let clashes = plan.items.filter { $0.clash }
        var cancelled = false
        if !clashes.isEmpty {
            DispatchQueue.main.sync {
                let a = NSAlert()
                a.messageText = clashes.count == 1 ? "\u{201C}\(DLRunner.name(clashes[0].target))\u{201D} is already in the output folder"
                    : "\(clashes.count) of these are already in the output folder"
                a.informativeText = "Keep Both saves the new ones as \u{201C}name 2\u{201D}. Replace puts the earlier ones in the Trash first. Skip delivers only the others."
                a.addButton(withTitle: "Keep Both")
                a.addButton(withTitle: "Replace")
                a.addButton(withTitle: "Skip")
                a.addButton(withTitle: "Cancel")
                if let w = window { a.window.appearance = w.appearance }
                switch a.runModal() {
                case .alertFirstButtonReturn: plan.keepBoth(exists: { fm.fileExists(atPath: $0) })
                case .alertSecondButtonReturn: replace = true
                case .alertThirdButtonReturn: plan.skipClashes()
                default: cancelled = true
                }
            }
        }
        if cancelled {
            DispatchQueue.main.async { self.pending -= 1; self.updateBusy(); self.appendResult("   cancelled: nothing was delivered.") }
            return
        }
        let runner = DLRunner(env: env, format: format, photoshopApp: app)
        runner.cancelled = { [weak self] in (self?.stopFlag.value ?? 1) != 0 }
        runner.progress = { [weak self] done, total, name in
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.progress.maxValue = Double(max(1, total))
                s.progress.doubleValue = Double(done)
                s.status.stringValue = done < total ? "\(format.name): \(done + 1) of \(total) \u{2014} \(name)" : "\(format.name): finishing\u{2026}"
            }
        }
        let r = runner.run(plan, outDir: outDir, replace: replace)
        if !r.made.isEmpty || replace { PluginKit.shared.foldersChanged([outDir]) }
        DispatchQueue.main.async {
            self.pending -= 1
            self.updateBusy()
            self.status.stringValue = r.summary
            var lines = ["   " + r.summary]
            for m in r.made.prefix(200) { lines.append("   \u{2713} " + DLRunner.name(m)) }
            if r.made.count > 200 { lines.append("   \u{2026} and \(r.made.count - 200) more") }
            for f in r.failed { lines.append("   \u{2717} \(f.name): \(f.why)") }
            for s in r.skipped { lines.append("   \u{2013} \(s.name): \(s.why)") }
            self.appendResult(lines.joined(separator: "\n"))
        }
    }

    private func updateBusy() {
        stopButton.isEnabled = pending > 0
        if pending == 0 { stopFlag.value = 0 }      // Stop ends the drop in progress and the ones waiting
        if pending == 0 { progress.doubleValue = 0 }
        drop.subtitle = pending > 0 ? "busy \u{2014} more drops wait their turn" : "from PhotoLab or the Finder \u{2014} files or folders"
    }

    private func appendResult(_ s: String) {
        let a = NSAttributedString(string: (results.string.isEmpty ? "" : "\n") + s,
                                   attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        results.textStorage?.append(a)
        results.scrollToEndOfDocument(nil)
    }

    @objc private func stop(_ sender: Any?) {
        stopFlag.value = 1
        status.stringValue = "Stopping after the picture in progress\u{2026}"
    }
}
