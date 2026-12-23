// GoodbyeExamples.swift  (PhotoLab P24, alpha.172 - PLAN.md Decision Log 2026-12-22 "Goodbye Drill v3")
// Teaching the Goodbye Drill with both sides: bad eyes (shut or looking down), bad face (mid-word, distorted)
// and good. Each example is one face - the biggest in the picture, the speaker - cut out and kept in
// PhotoLab's own folder (Application Support/PhotoLab/Goodbye/Examples: examples.json and a JPEG per face),
// so a training never has to read the pictures again. Nothing is written to a picture, a sidecar or Elvis.
// Where examples come from: the Teach panel and right-click (drives and Elvis, there from Elvis's 1600 px
// preview, never an original), Unmark in the Goodbye Drill (a false alarm = good), and Test on Finished Jobs
// (colour classes, starred raws and the selects of jobs kept for training).
// The trainings before alpha.172 (GoodbyeTrainings.swift) stay as they are.

import AppKit

extension Notification.Name {
    static let goodbyeExamplesChanged = Notification.Name("PhotoLabGoodbyeExamplesChanged")
}

enum GoodbyeExampleStore {
    static var dir: String { return Paths.join(TrainingStore.dir, "Examples") }
    private static let indexName = "examples.json"
    /// Faces are read one after another, off the main thread.
    static let queue = DispatchQueue(label: "photolab.goodbye.examples", qos: .userInitiated)

    private static let lock = NSLock()
    private static var list: [GoodbyeExample]?
    private static var byKey: [String: GoodbyeExample] = [:]
    /// Marked a moment ago, its face still being read (nil inside: the mark is being taken off).
    private static var pending: [String: GoodbyeVerdict] = [:]

    static func load(from folder: String) -> [GoodbyeExample] {
        guard let d = FileManager.default.contents(atPath: Paths.join(folder, indexName)) else { return [] }
        return (try? JSONDecoder().decode([GoodbyeExample].self, from: d)) ?? []
    }

    /// With the lock held.
    private static func loaded() -> [GoodbyeExample] {
        if let l = list { return l }
        let l = load(from: dir)
        list = l
        reindex(l)
        return l
    }

    private static func reindex(_ l: [GoodbyeExample]) {
        byKey = [:]
        for e in l { byKey[e.key] = e }
    }

    static func all() -> [GoodbyeExample] { lock.lock(); defer { lock.unlock() }; return loaded() }

    static func example(_ path: String) -> GoodbyeExample? {
        lock.lock(); defer { lock.unlock() }
        return loaded().isEmpty ? nil : byKey[GoodbyeExample.key(path)]
    }

    /// What a picture was marked as by hand (the Contact Sheet's badge); selects and colour classes show themselves.
    static func badge(_ path: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if loaded().isEmpty && pending.isEmpty { return nil }
        let k = GoodbyeExample.key(path)
        if let p = pending[k] { return "Drill: " + p.title.lowercased() }
        guard let e = byKey[k], GoodbyeExample.rank(e.source) == 3 else { return nil }
        return "Drill: " + e.verdict.title.lowercased()
    }

    static func setPending(_ paths: [String], _ v: GoodbyeVerdict?) {
        lock.lock()
        for p in paths { pending[GoodbyeExample.key(p)] = v }
        lock.unlock()
    }

    private static func changed() { DispatchQueue.main.async { NotificationCenter.default.post(name: .goodbyeExamplesChanged, object: nil) } }

    /// With the lock held. false: the list could not be saved.
    private static func save(_ l: [GoodbyeExample]) -> Bool {
        list = l
        reindex(l)
        guard let d = try? JSONEncoder().encode(l) else { return false }
        return App.files.writeData(d, to: Paths.join(dir, indexName))
    }

    /// New examples with their pictures. Returns false when something could not be saved.
    @discardableResult
    static func add(_ new: [(example: GoodbyeExample, jpeg: Data)]) -> Bool {
        guard !new.isEmpty else { return true }
        var ok = true
        var kept: [GoodbyeExample] = []
        for n in new {
            if App.files.writeData(n.jpeg, to: Paths.join(dir, n.example.id + ".jpg")) { kept.append(n.example) } else { ok = false }
        }
        lock.lock()
        var l = loaded()
        let dropped = GoodbyeExample.merge(kept, into: &l)
        if !save(l) { ok = false }
        lock.unlock()
        for e in dropped { App.files.removeOwned(Paths.join(dir, e.id + ".jpg")) }
        changed()
        if !ok { App.log.warn("W-GOODBYE-1 some taught faces could not be saved in PhotoLab's folder") }
        return ok
    }

    static func remove(_ paths: [String]) -> Int { return remove(keys: Set(paths.map { GoodbyeExample.key($0) })) }

    static func remove(keys: Set<String>) -> Int {
        lock.lock()
        let l = loaded()
        let gone = l.filter { keys.contains($0.key) }
        if !gone.isEmpty { _ = save(l.filter { !keys.contains($0.key) }) }
        lock.unlock()
        for e in gone { App.files.removeOwned(Paths.join(dir, e.id + ".jpg")) }
        if !gone.isEmpty { changed() }
        return gone.count
    }

    /// Import PhotoLab Data: the examples in `folder` this Mac does not have.
    static func missing(from folder: String) -> [GoodbyeExample] {
        let have = Set(all().map { $0.key })
        return load(from: folder).filter { !have.contains($0.key) }
    }

    static func take(from folder: String) -> Int {
        let new = missing(from: folder).compactMap { e -> (example: GoodbyeExample, jpeg: Data)? in
            // The id is a file name here: only PhotoLab's own kind (a UUID) is taken.
            guard UUID(uuidString: e.id) != nil, let d = FileManager.default.contents(atPath: Paths.join(folder, e.id + ".jpg")) else { return nil }
            return (example: e, jpeg: d)
        }
        add(new)
        return new.count
    }

    /// The speaker's face of an analysed picture, as an example. nil: no face, or it could not be cut out.
    /// On a drive it is cut from the full-size picture (small faces in medium shots keep their detail).
    static func make(_ path: String, _ res: FaceResult, _ v: GoodbyeVerdict, source: String, job: String) -> (example: GoodbyeExample, jpeg: Data)? {
        guard let pic = res.picture,
              let f = res.faces.max(by: { ($0.face.box[2] - $0.face.box[0]) < ($1.face.box[2] - $1.face.box[0]) }) else { return nil }
        var from = pic
        var k = 1.0
        if !ElvisCatalog.isElvis(path), let full = FacePixels.picture(file: path, maxSide: 0), full.width > pic.width,
           (full.width > full.height) == (pic.width > pic.height) {
            from = full
            k = Double(full.width) / Double(pic.width)
        }
        let b = f.face.box.map { Double($0) * k }
        let side = max(b[2] - b[0], b[3] - b[1]) * 1.6
        let cx = (b[0] + b[2]) / 2, cy = (b[1] + b[3]) / 2
        guard let crop = Faces.crop(from, [cx - side / 2, cy - side / 2, side, side], maxSide: 640, rect: true),
              let jpeg = ImageMeta.jpegData(crop, quality: 0.9) else { return nil }
        let e = GoodbyeExample(id: UUID().uuidString, key: GoodbyeExample.key(path), name: Paths.lastComponent(path), verdict: v, source: source, job: job,
                               added: Date().timeIntervalSince1970, faceWidth: Int(b[2] - b[0]), yaw: f.face.pose.count == 3 ? f.face.pose[1] : nil)
        return (example: e, jpeg: jpeg)
    }

    /// An Elvis item without its preview gives only a small thumbnail: too little to judge a face.
    static func tooSmall(_ path: String, _ res: FaceResult) -> Bool {
        guard ElvisCatalog.isElvis(path), let p = res.picture else { return false }
        return max(p.width, p.height) < 800
    }

    /// Marks pictures by hand: their faces are read in the background. `done` on the main thread with a message.
    static func teach(_ pictures: [String], _ v: GoodbyeVerdict, source: String = "teach", done: @escaping (String) -> Void) {
        let pics = FacePictures.choose(pictures, isRaw: { PhotoFormats.isRaw(Paths.lastComponent($0)) })
        setPending(pics, v)
        changed()
        queue.async {
            var new: [(example: GoodbyeExample, jpeg: Data)] = []
            var none = 0, saved = true, count = 0
            var problem: String?
            for p in pics {
                let made = autoreleasepool { () -> (example: GoodbyeExample, jpeg: Data)? in
                    let res = Faces.shared.analyze(FaceWorkItem(id: 0, path: p, screen: false))
                    if res.engineMissing { problem = res.error ?? "The face engine could not start."; return nil }
                    return tooSmall(p, res) ? nil : make(p, res, v, source: source, job: Paths.parent(p))
                }
                if problem != nil { break }
                if let e = made { new.append(e); count += 1 } else { none += 1 }
                if new.count >= 10 { saved = add(new) && saved; new = [] }
            }
            saved = add(new) && saved
            setPending(pics, nil)
            changed()
            App.log.info("GOODBYE taught \(count) as \(v.rawValue) (\(source)), \(none) without a face, saved \(saved)")
            var msg = "\(count) saved as \(v.title.lowercased())."
            if none > 0 { msg += " \(none) left out (no face found, or no preview in Elvis)." }
            if !saved { msg += " Some could not be saved in PhotoLab's folder." }
            if let e = problem { msg = e }
            DispatchQueue.main.async { done(msg) }
        }
    }
}

/// Faces > Teach Goodbye Drill: a small panel that stays in front; its buttons mark the pictures selected in the
/// front window. The same is in the right-click menu.
final class GoodbyeTeachPanel: NSWindowController, NSWindowDelegate {
    private static var current: GoodbyeTeachPanel?
    private let info = NSTextField(labelWithString: "")
    private let total = NSTextField(labelWithString: "")

    static func show() {
        let w = current ?? GoodbyeTeachPanel()
        current = w
        w.count()
        w.window?.orderFront(nil)
    }

    init() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 200), styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.title = "Teach Goodbye Drill"
        p.isReleasedWhenClosed = false
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.hidesOnDeactivate = true
        super.init(window: p)
        p.delegate = self
        let head = NSTextField(wrappingLabelWithString: "Select pictures of the speaker, then say what they are. Judge only the face; leave doubtful ones alone.")
        head.preferredMaxLayoutWidth = 300
        func button(_ t: String, _ s: Selector, _ tip: String) -> NSButton {
            let b = NSButton(title: t, target: self, action: s)
            b.bezelStyle = .rounded
            b.toolTip = tip
            return b
        }
        let r1 = NSStackView(views: [button("Bad Eyes", #selector(eyes(_:)), "Eyes shut, or looking down at the notes."),
                                     button("Bad Face", #selector(face(_:)), "An ugly mid-word mouth, a distorted face."),
                                     button("Good", #selector(good(_:)), "A good expression - above all good mid-speech mouths.")])
        let r2 = NSStackView(views: [button("Remove Mark", #selector(removeMark(_:)), "Takes the mark (and the kept face) of the selected pictures off.")])
        info.lineBreakMode = .byWordWrapping
        info.maximumNumberOfLines = 3
        info.preferredMaxLayoutWidth = 300
        total.textColor = NSColor.secondaryLabelColor
        let st = NSStackView(views: [head, r1, r2, info, total])
        st.orientation = .vertical
        st.alignment = .leading
        st.spacing = 8
        st.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        st.translatesAutoresizingMaskIntoConstraints = false
        p.contentView?.addSubview(st)
        if let c = p.contentView {
            NSLayoutConstraint.activate([st.topAnchor.constraint(equalTo: c.topAnchor), st.leadingAnchor.constraint(equalTo: c.leadingAnchor),
                                         st.trailingAnchor.constraint(equalTo: c.trailingAnchor), st.bottomAnchor.constraint(equalTo: c.bottomAnchor)])
        }
        NotificationCenter.default.addObserver(self, selector: #selector(examplesChanged(_:)), name: .goodbyeExamplesChanged, object: nil)
        if !p.setFrameUsingName("PhotoLabGoodbyeTeach") { p.center() }
        p.setFrameAutosaveName("PhotoLabGoodbyeTeach")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func examplesChanged(_ n: Notification) { count() }

    private func count() { total.stringValue = "In all: " + GoodbyeExample.summary(GoodbyeExampleStore.all()) }

    private func mark(_ v: GoodbyeVerdict?) {
        guard let pane = Faces.frontPane else { NSSound.beep(); info.stringValue = "Open a folder and select pictures first."; return }
        pane.teachDrill(v) { [weak self] m in self?.info.stringValue = m }
    }

    @objc private func eyes(_ sender: Any?) { mark(.badEyes) }
    @objc private func face(_ sender: Any?) { mark(.badFace) }
    @objc private func good(_ sender: Any?) { mark(.good) }
    @objc private func removeMark(_ sender: Any?) { mark(nil) }

    func windowWillClose(_ notification: Notification) { GoodbyeTeachPanel.current = nil }
}

extension BrowserPane {
    /// The selected pictures marked for the drill (nil: the mark taken off). `say` gets what happened, on the main thread.
    func teachDrill(_ v: GoodbyeVerdict?, say: @escaping (String) -> Void) {
        let pics = selectedPictures.map { $0.path }.filter { !ArchiveCatalog.isArchive($0) }
        guard !pics.isEmpty else { NSSound.beep(); say("Select pictures first."); return }
        guard let v = v else {
            GoodbyeExampleStore.queue.async { [weak self] in
                let n = GoodbyeExampleStore.remove(pics)
                DispatchQueue.main.async { self?.grid.needsDisplay = true; say("\(n) mark\(n == 1 ? "" : "s") taken off.") }
            }
            return
        }
        say("Reading the face\(pics.count == 1 ? "" : "s")\u{2026}")
        GoodbyeExampleStore.teach(pics, v) { [weak self] m in self?.grid.needsDisplay = true; say(m) }
        grid.needsDisplay = true
    }

    private func teachFromMenu(_ v: GoodbyeVerdict?) {
        teachDrill(v) { [weak self] m in self?.photoBar.status.stringValue = "Goodbye Drill: " + m }
    }

    @objc func teachDrillBadEyes(_ sender: Any?) { teachFromMenu(.badEyes) }
    @objc func teachDrillBadFace(_ sender: Any?) { teachFromMenu(.badFace) }
    @objc func teachDrillGood(_ sender: Any?) { teachFromMenu(.good) }
    @objc func teachDrillRemove(_ sender: Any?) { teachFromMenu(nil) }

    /// Right-click > Teach Goodbye Drill (drives and Elvis).
    func teachDrillMenu() -> NSMenu {
        let m = NSMenu()
        for (t, s) in [("Bad Eyes (shut or looking down)", #selector(teachDrillBadEyes(_:))), ("Bad Face (mid-word, distorted)", #selector(teachDrillBadFace(_:))),
                       ("Good", #selector(teachDrillGood(_:))), ("Remove Mark", #selector(teachDrillRemove(_:)))] {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: "")
            i.target = self
            if s == #selector(teachDrillRemove(_:)) { m.addItem(NSMenuItem.separator()) }
            m.addItem(i)
        }
        return m
    }
}
