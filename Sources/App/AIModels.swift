// AIModels.swift  (PhotoLab: Window > AI Models)
// Every model file PhotoLab can use, in one place: what is there, what is missing and what for, and
// a drop area that copies dropped models into PhotoLab's own Models folder (Application Support/
// PhotoLab/Models), so nobody keeps them on a Desktop. Copies go through FileOperations.copyVerified;
// a different file of the same name goes to the Trash first. Unknown files are listed, not copied.
// The face engine and CLIP look in the Models folder first (a face models folder picked before
// keeps working until its files are imported).

import AppKit

enum AIModels {
    struct File {
        let name: String
        let required: Bool        // the group does not work without it
        let note: String
    }

    struct Group {
        let title: String
        let usedFor: String
        let files: [File]
    }

    static let groups: [Group] = [
        Group(title: "Faces (InsightFace buffalo_l)", usedFor: "Identify faces, names, Auto Tag, Review Unknown Faces, the Goodbye Drill",
              files: [File(name: "det_10g.onnx", required: true, note: "finds faces"),
                      File(name: "w600k_r50.onnx", required: true, note: "recognises people"),
                      File(name: "1k3d68.onnx", required: false, note: "eyes and head pose - the name rules and the Goodbye Drill need it"),
                      File(name: "genderage.onnx", required: false, note: "gender and age")]),
        Group(title: "CLIP, pictures", usedFor: "Find Similar Pictures, the Goodbye Drill's unusual expressions",
              files: [File(name: ClipEngine.fileName, required: true, note: "what a picture looks like")]),
        Group(title: "CLIP, text", usedFor: "Find by Description",
              files: [File(name: ClipEngine.textFileName, required: true, note: "what words mean"),
                      File(name: ClipEngine.mergesFileName, required: true, note: "how words are split")]),
    ]

    static var knownNames: Set<String> { return Set(groups.flatMap { $0.files.map { $0.name } }) }

    /// PhotoLab's own Models folder.
    static var folder: String { return Paths.join(App.files.supportDir, "Models") }

    /// Where a model is found now: the Models folder first, then the places used before (nil = missing).
    static func location(_ name: String) -> String? {
        let fm = FileManager.default
        var places = [Paths.join(folder, name)]
        if let old = UserDefaults.standard.string(forKey: "faces.models") {
            places += [Paths.join(old, name), Paths.join(Paths.parent(old), name)]
        }
        places.append(Paths.join(Paths.join(App.files.facesDir, "buffalo_l"), name))
        return places.first { fm.fileExists(atPath: $0) }
    }

    enum State { case ready, partly, missing }

    static func state(_ g: Group) -> State {
        let have = g.files.map { location($0.name) != nil }
        if zip(g.files, have).contains(where: { $0.0.required && !$0.1 }) { return .missing }
        return have.contains(false) ? .partly : .ready
    }

    /// Dropped files and folders (a folder's own files, one level) -> what will be imported, and the
    /// names that are not models PhotoLab uses.
    static func sort(_ dropped: [String]) -> (models: [String], unknown: [String]) {
        let fm = FileManager.default
        let known = knownNames
        var models: [String: String] = [:], unknown: [String] = []
        for p in dropped {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            let files = isDir.boolValue ? ((try? fm.contentsOfDirectory(atPath: p)) ?? []).filter { !$0.hasPrefix(".") }.map { Paths.join(p, $0) } : [p]
            for f in files {
                let n = Paths.lastComponent(f)
                if known.contains(n) { models[n] = f } else if !isDir.boolValue { unknown.append(n) }
            }
        }
        return (models.values.sorted(), unknown)
    }

    /// Copies models into the Models folder (background; `done` on the main thread with a report).
    static func importFiles(_ paths: [String], done: @escaping (String) -> Void) {
        let target = folder
        DispatchQueue.global(qos: .userInitiated).async {
            var lines: [String] = []
            do { try App.ops.ensureFolders(target) } catch {
                DispatchQueue.main.async { done("The Models folder could not be made. Nothing was imported.") }
                return
            }
            for src in paths {
                let name = Paths.lastComponent(src)
                let dst = Paths.join(target, name)
                if src == dst { continue }
                var e: Int32 = 0
                if let a = Sys.lstatInfo(dst, &e), let b = Sys.lstatInfo(src, &e), a.size == b.size, FileManager.default.contentsEqual(atPath: src, andPath: dst) {
                    lines.append("\(name): already there")
                    continue
                }
                if Sys.exists(dst) {                                   // a different file of that name: to the Trash
                    let r = App.ops.trash([dst])
                    if !r.failed.isEmpty { lines.append("\(name): not imported (the old one could not go to the Trash)"); continue }
                }
                do {
                    _ = try App.ops.copyVerified(src, to: dst)
                    lines.append("\(name): imported")
                } catch {
                    lines.append("\(name): not imported (\(error.localizedDescription))")
                }
            }
            App.log.info("AI MODELS: \(paths.count) file(s) offered, \(lines.filter { $0.hasSuffix("imported") }.count) imported")
            DispatchQueue.main.async {
                FaceEngine.shared.forgetModels()
                NotificationCenter.default.post(name: AIModelsWindow.changed, object: nil)
                done(lines.joined(separator: "\n"))
            }
        }
    }
}

// MARK: - The window

final class AIModelsWindow: NSWindowController, NSWindowDelegate {
    static let changed = Notification.Name("PhotoLabAIModelsChanged")
    private static var current: AIModelsWindow?

    static func show() {
        let w = current ?? AIModelsWindow()
        current = w
        w.refresh()
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    private let summary = NSTextField(labelWithString: "")
    private let list = NSStackView()
    private let drop = ModelDropView()
    private let report = NSTextField(wrappingLabelWithString: "")

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "AI Models"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabAIModels") { w.center() }
        w.setFrameAutosaveName("PhotoLabAIModels")
        NotificationCenter.default.addObserver(forName: AIModelsWindow.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let v = window?.contentView else { return }
        summary.font = NSFont.boldSystemFont(ofSize: 13)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        drop.onDrop = { [weak self] paths in self?.dropped(paths) }
        report.textColor = .secondaryLabelColor
        let reveal = NSButton(title: "Show Models Folder", target: self, action: #selector(revealFolder(_:)))
        let stack = NSStackView(views: [summary, list, drop, report, reveal])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            drop.widthAnchor.constraint(equalTo: stack.widthAnchor),
            drop.heightAnchor.constraint(equalToConstant: 90),
            report.widthAnchor.constraint(equalTo: stack.widthAnchor)])
    }

    func refresh() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var missing: [String] = []
        var optional: [String] = []
        for g in AIModels.groups {
            let st = AIModels.state(g)
            let dot = NSTextField(labelWithString: "\u{25CF}")
            dot.textColor = st == .ready ? .systemGreen : (st == .partly ? .systemOrange : .systemRed)
            let title = NSTextField(labelWithString: g.title)
            title.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
            let head = NSStackView(views: [dot, title])
            head.orientation = .horizontal
            let used = NSTextField(wrappingLabelWithString: "For: " + g.usedFor)
            used.textColor = .secondaryLabelColor
            var lines: [String] = []
            for f in g.files {
                let at = AIModels.location(f.name)
                let whereText = at == nil ? "missing" : (Paths.parent(at!) == AIModels.folder ? "ready" : "ready (in the folder used before - drop it here to import)")
                lines.append("\(at == nil ? "\u{2717}" : "\u{2713}") \(f.name) - \(f.note)\(f.required ? "" : " (recommended)"): \(whereText)")
                if at == nil { if f.required { missing.append(f.name) } else { optional.append(f.name) } }
            }
            let files = NSTextField(wrappingLabelWithString: lines.joined(separator: "\n"))
            files.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            let box = NSStackView(views: [head, used, files])
            box.orientation = .vertical
            box.alignment = .leading
            box.spacing = 3
            list.addArrangedSubview(box)
            files.preferredMaxLayoutWidth = 520
            used.preferredMaxLayoutWidth = 520
        }
        if missing.isEmpty && optional.isEmpty {
            summary.stringValue = "\u{25CF} You have all the models PhotoLab uses."
            summary.textColor = .systemGreen
        } else if missing.isEmpty {
            summary.stringValue = "\u{25CF} Everything works. Recommended: \(optional.joined(separator: ", ")) - drop them below."
            summary.textColor = .systemOrange
        } else {
            summary.stringValue = "\u{25CF} Missing \(missing.joined(separator: ", ")) - drop them below to import."
            summary.textColor = .systemRed
        }
        summary.lineBreakMode = .byWordWrapping
        summary.maximumNumberOfLines = 0
        summary.preferredMaxLayoutWidth = 528
    }

    private func dropped(_ paths: [String]) {
        let s = AIModels.sort(paths)
        var head = ""
        if !s.unknown.isEmpty { head = "Not models PhotoLab uses (left alone): " + s.unknown.joined(separator: ", ") + "\n" }
        if s.models.isEmpty { report.stringValue = head + "Nothing to import."; return }
        report.stringValue = head + "Importing \(s.models.count) file(s)\u{2026}"
        drop.busy = true
        AIModels.importFiles(s.models) { [weak self] r in
            self?.drop.busy = false
            self?.report.stringValue = head + r + "\nThe files you dropped were copied; you may delete them."
        }
    }

    @objc private func revealFolder(_ sender: Any?) {
        try? App.ops.ensureFolders(AIModels.folder)
        PhotoLabReveal.show(AIModels.folder, open: true)
    }
}

/// The drop area: files and folders from the Finder or a PhotoLab window.
final class ModelDropView: NSView {
    var onDrop: (([String]) -> Void)?
    var busy = false { didSet { needsDisplay = true } }
    private var hot = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType"), .fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func paths(_ s: NSDraggingInfo) -> [String] {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.map { $0.path }
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        guard !busy, !paths(s).isEmpty else { return [] }
        hot = true
        return .copy
    }

    override func draggingExited(_ s: NSDraggingInfo?) { hot = false }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        hot = false
        let p = paths(s)
        guard !busy, !p.isEmpty else { return false }
        onDrop?(p)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        path.lineWidth = 2
        path.setLineDash([6, 4], count: 2, phase: 0)
        (hot ? NSColor.controlAccentColorCompat : NSColor.tertiaryLabelColor).setStroke()
        path.stroke()
        let text = busy ? "Importing\u{2026}" : "Drop model files or a folder of them here"
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
        let s = NSAttributedString(string: text, attributes: a)
        let sz = s.size()
        s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
    }
}

extension NSColor {
    /// The accent colour on 10.14+, the selection blue on 10.13.
    static var controlAccentColorCompat: NSColor {
        if #available(macOS 10.14, *) { return .controlAccentColor }
        return .alternateSelectedControlColor
    }
}
