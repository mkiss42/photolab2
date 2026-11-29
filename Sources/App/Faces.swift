// Faces.swift  (PhotoLab P22, PLAN.md section 8)
// The Faces menu: Identify from Screen (Ctrl-Option-Cmd-F, also when PhotoLab is in the background):
// drag over any part of the screen - a video, a remote desktop, a PSD, a print held up to a camera
// app - and the faces in it are named in a floating panel. Unknown faces can be named there, which
// stores them. The face database can be imported (a road database, the migration tool's file) and
// exported. The engine and the database work off the main thread.

import AppKit
import Carbon.HIToolbox

struct IdentifiedFace {
    var face: FoundFace
    var match: FaceMatch
    var image: CGImage?
    var namedAs: String?
}

final class Faces: NSObject {
    static let shared = Faces()
    let queue = DispatchQueue(label: "photolab.faces", qos: .userInitiated)
    private let d = UserDefaults.standard

    /// The folder with the buffalo_l models (det_10g.onnx, w600k_r50.onnx).
    var modelsDir: String {
        get { return d.string(forKey: "faces.models") ?? Paths.join(App.files.facesDir, "buffalo_l") }
        set { d.set(newValue, forKey: "faces.models") }
    }

    /// This Mac's id in the face records (made once).
    var origin: String {
        if let o = d.string(forKey: "faces.origin") { return o }
        let o = UUID().uuidString
        d.set(o, forKey: "faces.origin")
        return o
    }

    private var dbStore: FaceDB?
    /// The face database (opened on the faces queue the first time).
    var db: FaceDB {
        if let x = dbStore { return x }
        let x = FaceDB(path: Paths.join(App.files.facesDir, FaceDB.fileName), origin: origin, files: App.files)
        dbStore = x
        return x
    }

    // MARK: Menu

    func menu() -> NSMenu {
        let m = NSMenu(title: "Faces")
        let idf = NSMenuItem(title: "Identify from Screen\u{2026}", action: #selector(identifyFromScreen(_:)), keyEquivalent: "f")
        idf.keyEquivalentModifierMask = [.command, .option, .control]
        idf.target = self
        m.addItem(idf)
        let file = NSMenuItem(title: "Identify Faces in Picture\u{2026}", action: #selector(identifyFile(_:)), keyEquivalent: "")
        file.target = self
        m.addItem(file)
        m.addItem(NSMenuItem.separator())
        for (t, s) in [("Face Database Info", #selector(info(_:))), ("Import Face Database\u{2026}", #selector(importDB(_:))),
                       ("Export Face Database\u{2026}", #selector(exportDB(_:))), ("Face Models Folder\u{2026}", #selector(chooseModels(_:)))] {
            let it = NSMenuItem(title: t, action: s, keyEquivalent: "")
            it.target = self
            m.addItem(it)
        }
        return m
    }

    // MARK: Global hotkey (Carbon: works on 10.13, needs no permission)

    private var hotKey: EventHotKeyRef?

    func registerHotKey() {
        guard hotKey == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
            DispatchQueue.main.async { Faces.shared.identifyFromScreen(nil) }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x504C4643), id: 1)   // 'PLFC'
        let mods = UInt32(cmdKey | optionKey | controlKey)
        let st = RegisterEventHotKey(UInt32(kVK_ANSI_F), mods, id, GetApplicationEventTarget(), 0, &hotKey)
        App.log.info("FACES hotkey Ctrl-Option-Cmd-F " + (st == noErr ? "registered" : "not registered (\(st))"))
    }

    // MARK: Identify

    private var capturing = false

    @objc func identifyFromScreen(_ sender: Any?) {
        guard !capturing else { return }
        capturing = true
        queue.async {
            let pic = App.files.captureScreenArea()
            DispatchQueue.main.async { self.capturing = false }
            guard let path = pic else {
                App.log.info("FACES screen: no area chosen (Esc), or Screen Recording is not allowed for PhotoLab")
                return
            }
            self.identify(file: path, source: "screen", removeAfter: true)
        }
    }

    @objc func identifyFile(_ sender: Any?) {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.allowsMultipleSelection = false
        p.message = "Choose a picture to find faces in"
        guard p.runModal() == .OK, let path = p.url?.path else { return }
        queue.async { self.identify(file: path, source: Paths.lastComponent(path), removeAfter: false) }
    }

    /// On the faces queue.
    func identify(file path: String, source: String, removeAfter: Bool) {
        let t0 = Date()
        let px = FacePixels.from(file: path)
        if removeAfter { App.files.removeOwned(path) }
        guard let im = px else {
            DispatchQueue.main.async { FacePanel.show(error: "The picture could not be read.") }
            return
        }
        guard let found = FaceEngine.shared.faces(in: im, models: modelsDir) else {
            let e = FaceEngine.shared.lastError
            App.log.warn("E-FACES-1 \(e)")
            DispatchQueue.main.async { FacePanel.show(error: e + (FaceEngine.runtimeVersion == nil ? "" : "\n\nFaces > Face Models Folder\u{2026} chooses the folder.")) }
            return
        }
        let db = self.db
        let list = found.map { f in IdentifiedFace(face: f, match: db.match(f.vector), image: FaceEngine.faceImage(im, points: f.points)) }
        let secs = Date().timeIntervalSince(t0)
        App.log.info("FACES identify \(source.hasPrefix("/") ? "file" : source): \(list.count) face(s), \(list.filter { $0.match.isMatch }.count) known, \(String(format: "%.2f", secs)) s")
        DispatchQueue.main.async { FacePanel.show(list, source: source) }
    }

    // MARK: Database

    @objc func info(_ sender: Any?) {
        queue.async {
            let ppl = self.db.livePeople.count, n = self.db.liveFaceCount
            let ver = FaceEngine.runtimeVersion ?? "none in this build"
            let models = self.modelsDir
            let ok = FileManager.default.fileExists(atPath: Paths.join(models, "w600k_r50.onnx"))
            DispatchQueue.main.async {
                let a = NSAlert()
                a.messageText = "Face database: \(ppl) people, \(n) faces"
                a.informativeText = "Kept on this Mac (PhotoLab's own folder).\nFace engine: onnxruntime \(ver).\nModels: \(models)" + (ok ? "" : " - not found there")
                a.runModal()
            }
        }
    }

    @objc func chooseModels(_ sender: Any?) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.message = "Choose the buffalo_l folder (with det_10g.onnx and w600k_r50.onnx)"
        guard p.runModal() == .OK, let path = p.url?.path else { return }
        guard FileManager.default.fileExists(atPath: Paths.join(path, "det_10g.onnx")), FileManager.default.fileExists(atPath: Paths.join(path, "w600k_r50.onnx")) else {
            let a = NSAlert()
            a.messageText = "That folder has no buffalo_l models"
            a.informativeText = "It needs det_10g.onnx and w600k_r50.onnx (InsightFace buffalo_l, as the face tool uses)."
            a.runModal()
            return
        }
        modelsDir = path
    }

    @objc func importDB(_ sender: Any?) {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.message = "Choose a PhotoLab face database file (.plfaces: exported, or made by the migration tool)"
        guard p.runModal() == .OK, let path = p.url?.path else { return }
        queue.async {
            guard let recs = FaceDB.records(fromFile: path) else {
                DispatchQueue.main.async { FacePanel.alert("That file is not a PhotoLab face database.", "Nothing was changed.") }
                return
            }
            let before = (self.db.livePeople.count, self.db.liveFaceCount)
            let n = self.db.merge(records: recs)
            let after = (self.db.livePeople.count, self.db.liveFaceCount)
            App.log.info("FACES import \(recs.count) records, \(n) new")
            DispatchQueue.main.async {
                FacePanel.alert("Imported: \(n) new change(s)", "People: \(before.0) \u{2192} \(after.0). Faces: \(before.1) \u{2192} \(after.1). Changes already here were left out.")
            }
        }
    }

    @objc func exportDB(_ sender: Any?) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Faces.plfaces"
        p.message = "Where the face database goes (for the road, or to merge at home)"
        guard p.runModal() == .OK, let path = p.url?.path else { return }
        queue.async {
            let tmp = Paths.join(App.files.tempDir, "export-\(UUID().uuidString).plfaces")
            _ = App.files.makeDir(App.files.tempDir)
            guard App.files.writeText(self.db.exportText(), to: tmp) else { return }
            var msg = ""
            do {
                let final = try App.ops.copyVerified(tmp, to: path)
                msg = "Saved as \(Paths.lastComponent(final)) and checked."
            } catch {
                msg = "Not saved: \(error). Nothing was lost."
            }
            App.files.removeOwned(tmp)
            DispatchQueue.main.async { FacePanel.alert("Face database export", msg) }
        }
    }

    /// Name a face (store it for that person). On the faces queue.
    func name(_ f: IdentifiedFace, as name: String, source: String) -> FaceMatch {
        db.addFace(person: name, vector: f.face.vector, source: source, box: f.face.box, score: f.face.score)
        App.log.info("FACES named a face (\(source.hasPrefix("/") ? "file" : source))")
        return db.match(f.face.vector)
    }
}

/// The floating panel with the faces found.
final class FacePanel: NSWindowController, NSWindowDelegate {
    static var shared: FacePanel?
    private let stack = NSStackView()
    private var faces: [IdentifiedFace] = []
    private var source = ""
    private let header = NSTextField(labelWithString: "")

    static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    static func show(error: String) { alert("Faces", error) }

    static func show(_ faces: [IdentifiedFace], source: String) {
        let w = shared ?? FacePanel()
        shared = w
        w.faces = faces
        w.source = source
        w.reload()
        w.showWindow(nil)
        w.window?.orderFrontRegardless()
    }

    init() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 420),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        p.title = "Faces"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        super.init(window: p)
        p.delegate = self
        if !p.setFrameUsingName("PhotoLabFaces") { p.center() }
        p.setFrameAutosaveName("PhotoLabFaces")
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let c = window?.contentView else { return }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor), stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor), stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        let copy = NSButton(title: "Copy Names", target: self, action: #selector(copyNames(_:)))
        copy.bezelStyle = .rounded
        let again = NSButton(title: "Identify from Screen", target: Faces.shared, action: #selector(Faces.identifyFromScreen(_:)))
        again.bezelStyle = .rounded
        let bar = NSStackView(views: [header, NSView(), again, copy])
        bar.orientation = .horizontal
        header.textColor = NSColor.secondaryLabelColor
        header.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [scroll, bar] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: c.topAnchor), scroll.leadingAnchor.constraint(equalTo: c.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            bar.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            bar.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8), bar.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            bar.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -8),
        ])
    }

    private func reload() {
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        let known = faces.filter { $0.match.isMatch }.count
        header.stringValue = faces.isEmpty ? "No faces found" : "\(faces.count) face\(faces.count == 1 ? "" : "s"), \(known) known"
        // Left to right, as they are in the picture.
        for (i, f) in faces.enumerated().sorted(by: { $0.element.face.box[0] < $1.element.face.box[0] }) {
            stack.addArrangedSubview(row(f, i))
        }
    }

    private func row(_ f: IdentifiedFace, _ i: Int) -> NSView {
        let iv = NSImageView()
        if let cg = f.image { iv.image = NSImage(cgImage: cg, size: NSSize(width: 64, height: 64)) }
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.widthAnchor.constraint(equalToConstant: 64).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let m = f.match
        let title = NSTextField(labelWithString: f.namedAs ?? (m.isMatch ? (m.person?.name ?? "?") : "Unknown"))
        title.font = NSFont.boldSystemFont(ofSize: 13)
        title.isSelectable = true
        var detail = ""
        if let p = m.person { detail = (m.isMatch ? "" : "closest: \(p.name), ") + String(format: "distance %.2f", m.distance) }
        if let s = m.second { detail += String(format: " \u{00B7} next: %@ %.2f", s.name, m.secondDistance) }
        if m.person == nil { detail = "the face database is empty" }
        let det = NSTextField(labelWithString: detail)
        det.font = NSFont.systemFont(ofSize: 10)
        det.textColor = NSColor.secondaryLabelColor
        let name = NSButton(title: m.isMatch || f.namedAs != nil ? "Not right? Name\u{2026}" : "Name\u{2026}", target: self, action: #selector(nameFace(_:)))
        name.bezelStyle = .rounded
        name.controlSize = .small
        name.tag = i
        let text = NSStackView(views: [title, det, name])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let r = NSStackView(views: [iv, text])
        r.orientation = .horizontal
        r.alignment = .top
        r.spacing = 8
        return r
    }

    @objc private func nameFace(_ sender: NSButton) {
        let i = sender.tag
        guard i >= 0 && i < faces.count else { return }
        let a = NSAlert()
        a.messageText = "Who is this?"
        a.informativeText = "The face is stored for this person (a new person if the name is new), so they are known from now on."
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        tf.stringValue = faces[i].match.isMatch ? "" : (faces[i].match.person?.name ?? "")
        a.accessoryView = tf
        a.addButton(withTitle: "Store")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tf
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let n = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        let f = faces[i], src = source
        Faces.shared.queue.async {
            let m = Faces.shared.name(f, as: n, source: src)
            DispatchQueue.main.async {
                guard let s = FacePanel.shared, i < s.faces.count else { return }
                s.faces[i].namedAs = n
                s.faces[i].match = m
                s.reload()
            }
        }
    }

    @objc private func copyNames(_ sender: Any?) {
        let names = faces.sorted { $0.face.box[0] < $1.face.box[0] }.compactMap { f -> String? in
            f.namedAs ?? (f.match.isMatch ? f.match.person?.name : nil)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names.joined(separator: ", "), forType: .string)
    }
}
