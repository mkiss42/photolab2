// Faces.swift  (PhotoLab P22, PLAN.md section 8)
// The Faces menu: Identify from Screen (Ctrl-Option-Cmd-F, also when PhotoLab is in the background):
// drag over any part of the screen - a video, a remote desktop, a PSD, a print held up to a camera
// app - and the faces in it are shown in the Faces window (FaceWindow.swift, the face tool's window).
// Identify Faces in Selected Pictures (also in the files' right-click menu) analyses the pictures
// selected in any pane. Unknown faces are named there, which stores them. The face database can be
// imported (a road database, the migration tool's file) and exported. The engine and the database
// work off the main thread.

import AppKit
import Carbon.HIToolbox

struct IdentifiedFace {
    var face: FoundFace
    var match: FaceMatch
    var image: CGImage?          // the aligned 112 x 112 face the engine compared
    var crop: CGImage?           // the face box, for the list (at most 120 px)
    var namedAs: String?
    var sharpness: Float?        // the Goodbye Drill's: variance of the Laplacian on the aligned face
    var clip: [Float]?           // CLIP numbers of the face (Goodbye Drill, with the CLIP model)

    /// What the Goodbye Drill keeps of this face (pictureWidth: the analysed picture's).
    func drill(pictureWidth: Int) -> DrillFace {
        var d = DrillFace()
        d.geometry = face.landmarks.count == 68 ? FaceGeometry.features(face.landmarks, pose: face.pose) : []
        d.clip = clip
        d.identity = face.vector
        d.eye = face.eyeLeft < 0 ? -1 : min(face.eyeLeft, face.eyeRight)
        d.yaw = face.pose.count == 3 ? face.pose[1] : nil
        d.sharpness = sharpness
        d.widthShare = (face.box[2] - face.box[0]) / Float(max(1, pictureWidth))
        d.name = label
        return d
    }
    /// The name shown: given here, or the database's match.
    var label: String? { return namedAs ?? (match.isMatch ? match.person?.name : nil) }
}

/// One analysed picture.
struct FaceResult {
    var picture: CGImage?        // what the engine saw (upright, longest side at most 1600)
    var full: CGImage?           // screen grabs only: the whole capture (for Save Grabs)
    var faces: [IdentifiedFace] = []
    var error: String?
    var engineMissing = false    // models or runtime missing: the rest of the queue would fail too
    var meanLuma: Float?         // the picture's mean brightness (0-255) and share burnt out
    var burnt: Float?
}

final class Faces: NSObject {
    static let shared = Faces()
    let queue = DispatchQueue(label: "photolab.faces", qos: .userInitiated)
    private let d = UserDefaults.standard

    /// The folder with the buffalo_l models (det_10g.onnx, w600k_r50.onnx): PhotoLab's Models folder
    /// (Window > AI Models) when they are there, else the folder picked before.
    var modelsDir: String {
        get {
            let fm = FileManager.default
            let own = AIModels.folder
            if fm.fileExists(atPath: Paths.join(own, "det_10g.onnx")) && fm.fileExists(atPath: Paths.join(own, "w600k_r50.onnx")) { return own }
            return d.string(forKey: "faces.models") ?? Paths.join(App.files.facesDir, "buffalo_l")
        }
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
    private let dbLock = NSLock()

    /// The face database in use: a name ("faces" = faces.sqlite; others e.g. "road" = road.sqlite), all
    /// in PhotoLab's Faces folder. The Database Manager's "Switch to this DB" changes it.
    var databaseName: String {
        get { return d.string(forKey: "faces.database") ?? "faces" }
        set { d.set(newValue, forKey: "faces.database") }
    }

    static func databasePath(_ name: String) -> String {
        return Paths.join(App.files.facesDir, name == "faces" ? FaceDB.fileName : name + ".sqlite")
    }

    /// Names a face database may have: letters, digits, space, - and _ (it becomes a file name).
    static func validDatabaseName(_ n: String) -> Bool {
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        return !n.isEmpty && n.count <= 60 && !n.hasPrefix(".") && n.unicodeScalars.allSatisfy { ok.contains($0) }
    }

    /// The face database (opened the first time it is needed).
    var db: FaceDB {
        dbLock.lock(); defer { dbLock.unlock() }
        if let x = dbStore { return x }
        let x = FaceDB(path: Faces.databasePath(databaseName), origin: origin, files: App.files)
        // alpha.58 (P20): the main database is shared on the lab network.
        if databaseName == "faces" { x.onLocalChange = { LabNetwork.shared.facesChanged() } }
        dbStore = x
        return x
    }

    /// Use another face database from now on (made, empty, if it is new).
    func switchDatabase(_ name: String) {
        dbLock.lock()
        databaseName = name
        dbStore = nil
        dbLock.unlock()
        PreviewFaces.shared.forgetAll()
        App.log.info("FACES database switched (\(name == "faces" ? "main" : "other"))")
    }

    // MARK: Menu

    func menu() -> NSMenu {
        let m = NSMenu(title: "Faces")
        let idf = NSMenuItem(title: "Identify from Screen", action: #selector(identifyFromScreen(_:)), keyEquivalent: "f")
        idf.keyEquivalentModifierMask = [.command, .option, .control]
        idf.target = self
        m.addItem(idf)
        let full = NSMenuItem(title: "Identify Full Screen", action: #selector(identifyFullScreen(_:)), keyEquivalent: "")
        full.target = self
        m.addItem(full)
        // Through the responder chain: the pane whose selection it is.
        m.addItem(NSMenuItem(title: "Identify Faces in Selected Pictures", action: #selector(BrowserPane.identifyFacesInSelection(_:)), keyEquivalent: ""))
        let win = NSMenuItem(title: "Show Faces Window", action: #selector(showWindow(_:)), keyEquivalent: "")
        win.target = self
        m.addItem(win)
        let pf = NSMenuItem(title: "Faces on the Preview", action: #selector(togglePreviewFaces(_:)), keyEquivalent: "")
        pf.target = self
        m.addItem(pf)
        let rv = NSMenuItem(title: "Review Unknown Faces", action: #selector(showReview(_:)), keyEquivalent: "")
        rv.target = self
        m.addItem(rv)
        let cam = NSMenuItem(title: "Identify from Camera", action: #selector(identifyFromCamera(_:)), keyEquivalent: "")
        cam.target = self
        m.addItem(cam)
        m.addItem(NSMenuItem.separator())
        for (t, sel) in [("Database Manager", #selector(showDatabaseManager(_:))), ("Goodbye Drill", #selector(showGoodbyeDrill(_:))), ("Teach Goodbye Drill", #selector(showTeach(_:))), ("Test Goodbye Drill on Finished Jobs", #selector(showDrillTest(_:))),
                         ("Goodbye Drill Trainings", #selector(showTrainings(_:))),
                         ("Auto Tag", #selector(showAutoTag(_:))), ("Sort by Person (FTP Sorter)", #selector(showSorter(_:))),
                         ("FaceGrabber", #selector(showGrabber(_:))), ("Find a Person", #selector(showFindPerson(_:)))] {
            let it = NSMenuItem(title: t, action: sel, keyEquivalent: "")
            it.target = self
            m.addItem(it)
        }
        m.addItem(NSMenuItem.separator())
        for (t, s) in [("Face Database Info", #selector(info(_:))), ("Import Face Database", #selector(importDB(_:))),
                       ("Export Face Database", #selector(exportDB(_:))), ("AI Models\u{2026}", #selector(showAIModels(_:)))] {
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

    @objc func identifyFromScreen(_ sender: Any?) { capture(full: false) }
    @objc func identifyFullScreen(_ sender: Any?) { capture(full: true) }
    @objc func showWindow(_ sender: Any?) { FaceWindow.shared.present() }
    @objc func showDatabaseManager(_ sender: Any?) { FaceDatabaseManager.show() }
    @objc func showGoodbyeDrill(_ sender: Any?) { GoodbyeDrillWindow.show(folder: Faces.frontFolder) }
    @objc func showTrainings(_ sender: Any?) { TrainingsWindow.show() }
    @objc func showTeach(_ sender: Any?) { GoodbyeTeachPanel.show() }
    @objc func showDrillTest(_ sender: Any?) { GoodbyeTestWindow.show() }
    @objc func togglePreviewFaces(_ sender: Any?) { FastPreview.shared.toggleFaces() }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(togglePreviewFaces(_:)) { item.state = PreviewFaces.on ? .on : .off }
        return true
    }
    @objc func showReview(_ sender: Any?) { FaceReviewWindow.show(folder: Faces.frontFolder) }
    @objc func showAutoTag(_ sender: Any?) { FaceToolWindow.show(.autoTag, folder: Faces.frontFolder) }
    @objc func showSorter(_ sender: Any?) { FaceToolWindow.show(.sorter, folder: Faces.frontFolder) }
    @objc func showGrabber(_ sender: Any?) { FaceToolWindow.show(.grabber, folder: Faces.frontFolder) }
    @objc func showFindPerson(_ sender: Any?) { FaceToolWindow.show(.findPerson, folder: Faces.frontFolder) }
    @objc func identifyFromCamera(_ sender: Any?) { FaceCamera.shared.capture() }

    /// The folder of the front PhotoLab window's pane (the tools start with it filled in).
    static var frontFolder: String? {
        for w in [NSApp.mainWindow, NSApp.keyWindow] + NSApp.orderedWindows {
            if let bw = w?.windowController as? BrowserWindowController, let p = bw.focusedPane, !p.isFTP,
               !VirtualPlaces.isVirtual(p.currentPath) { return p.currentPath }
        }
        return nil
    }

    /// The front pane (to show a picture found by a tool).
    static var frontPane: BrowserPane? {
        for w in [NSApp.mainWindow] + NSApp.orderedWindows {
            if let bw = w?.windowController as? BrowserWindowController, let p = bw.focusedPane, !p.isFTP { return p }
        }
        return nil
    }

    /// The face tool's Select Area / Fullscreen: the Faces window steps aside while the screen is taken.
    func capture(full: Bool) {
        guard !capturing else { return }
        capturing = true
        let fw = FaceWindow.existing
        let wasShown = fw?.window?.isVisible == true
        fw?.window?.orderOut(nil)
        // Not on the faces queue: an analysis queue keeps running while the area is chosen.
        DispatchQueue.global(qos: .userInitiated).async {
            if full { usleep(250_000) }          // the window is gone from the screen first
            let pic = App.files.captureScreenArea(full: full)
            DispatchQueue.main.async {
                self.capturing = false
                guard let path = pic else {
                    App.log.info("FACES screen: no area chosen (Esc), or Screen Recording is not allowed for PhotoLab")
                    if wasShown { fw?.window?.orderFrontRegardless() }
                    return
                }
                FaceWindow.shared.analyzeScreen(path)
            }
        }
    }

    /// On the faces queue: one picture (FaceWindow's worker).
    /// db: another face database (Auto Tag's Persons Shown folder); only: these people alone.
    /// keepFull: also the full-size picture (FaceGrabber).
    /// clip: also each face's CLIP numbers (when the CLIP model is there).
    func analyze(_ it: FaceWorkItem, db otherDB: FaceDB? = nil, only: Set<String>? = nil, keepFull: Bool = false, clip: Bool = false) -> FaceResult {
        var r = FaceResult()
        let t0 = Date()
        // alpha.172: an Elvis item is judged from Elvis's own 1600 px preview, never its original (it may be on tape).
        var pic = ElvisCatalog.isElvis(it.path) ? ImageMeta.elvisPicture(it.path, maxPixels: 1600) : FacePixels.picture(file: it.path)
        if it.screen || keepFull {
            r.full = FacePixels.picture(file: it.path, maxSide: 0)
            if it.screen { App.files.removeOwned(it.path) }
            if pic == nil { pic = r.full }
        }
        guard let p = pic, let px = FacePixels.from(p) else {
            r.error = "This picture could not be read."
            return r
        }
        r.picture = p
        let ex = GoodbyeRules.exposure(px.p)
        r.meanLuma = ex.mean
        r.burnt = ex.burnt
        guard let found = FaceEngine.shared.faces(in: px, models: modelsDir) else {
            let e = FaceEngine.shared.lastError
            App.log.warn("E-FACES-1 \(e)")
            r.error = e + (FaceEngine.runtimeVersion == nil ? "" : "\n\nWindow > AI Models shows what is missing; drop the model files there to import them.")
            r.engineMissing = true
            return r
        }
        let db = otherDB ?? self.db
        // Left to right, as they are in the picture.
        r.faces = found.sorted { $0.box[0] < $1.box[0] }.map { f in
            let aligned = FaceEngine.faceImage(px, points: f.points)
            return IdentifiedFace(face: f, match: self.identify(f, db, only: only), image: aligned,
                                  crop: Faces.crop(p, f.box.map { Double($0) }, maxSide: 120), namedAs: nil,
                                  sharpness: aligned.flatMap { Faces.sharpness($0) })
        }
        if clip, let model = ClipEngine.modelPath(faceModels: modelsDir) {
            for i in r.faces.indices {
                let b = r.faces[i].face.box.map { Double($0) }
                let side = max(b[2] - b[0], b[3] - b[1]) * 1.6
                let cx = (b[0] + b[2]) / 2, cy = (b[1] + b[3]) / 2
                if let c = Faces.crop(p, [cx - side / 2, cy - side / 2, side, side], maxSide: 0, rect: true) {
                    r.faces[i].clip = ClipEngine.shared.embed(c, model: model)
                }
            }
        }
        App.log.info("FACES identify \(it.screen ? "screen" : "file"): \(r.faces.count) face(s), \(r.faces.filter { $0.match.isMatch }.count) known, \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
        return r
    }

    /// The Goodbye Drill's sharpness of an aligned face picture.
    static func sharpness(_ full: CGImage) -> Float? {
        // The middle of the aligned face (its corners are black outside the picture).
        let m = full.width / 7
        guard let im = full.cropping(to: CGRect(x: m, y: m, width: full.width - 2 * m, height: full.height - 2 * m)) else { return nil }
        let w = im.width, h = im.height
        var g = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &g, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
        return GoodbyeRules.sharpness(g.map { Float($0) }, w, h)
    }

    /// A part of a picture (x1, y1, x2, y2 or, with `rect`, x, y, w, h), scaled down to maxSide (0 = as is).
    static func crop(_ im: CGImage, _ box: [Double], maxSide: Int, rect: Bool = false) -> CGImage? {
        guard box.count >= 4 else { return nil }
        var r = rect ? CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
                     : CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1])
        r = r.integral.intersection(CGRect(x: 0, y: 0, width: im.width, height: im.height))
        guard r.width >= 1, r.height >= 1, let c = im.cropping(to: r) else { return nil }
        let side = max(c.width, c.height)
        guard maxSide > 0, side > maxSide else { return c }
        let f = CGFloat(maxSide) / CGFloat(side)
        let w = max(1, Int(CGFloat(c.width) * f)), h = max(1, Int(CGFloat(c.height) * f))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return c }
        ctx.interpolationQuality = .high
        ctx.draw(c, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? c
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

    @objc func showAIModels(_ sender: Any?) { AIModelsWindow.show() }

    @objc func chooseModels(_ sender: Any?) {
        guard let path = FolderChooser.choose(title: "Face Models", prompt: "Choose", start: modelsDir.isEmpty ? nil : modelsDir,
                                              message: "Choose the buffalo_l folder (with det_10g.onnx and w600k_r50.onnx)") else { return }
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
        guard let path = FolderChooser.chooseFiles(title: "Import Face Database", prompt: "Import",
                                                   message: "Choose a PhotoLab face database file (.plfaces: exported, or made by the migration tool)",
                                                   types: ["plfaces"]).first else { return }
        queue.async {
            guard let recs = FaceDB.records(fromFile: path) else {
                DispatchQueue.main.async { FaceWindow.alert("That file is not a PhotoLab face database.", "Nothing was changed.") }
                return
            }
            let before = (self.db.livePeople.count, self.db.liveFaceCount)
            let n = self.db.merge(records: recs)
            let after = (self.db.livePeople.count, self.db.liveFaceCount)
            App.log.info("FACES import \(recs.count) records, \(n) new")
            DispatchQueue.main.async {
                FaceWindow.alert("Imported: \(n) new change(s)", "People: \(before.0) \u{2192} \(after.0). Faces: \(before.1) \u{2192} \(after.1). Changes already here were left out.")
            }
        }
    }

    @objc func exportDB(_ sender: Any?) {
        guard let path = FolderChooser.saveFile(title: "Export Face Database", message: "Where the face database goes (for the road, or to merge at home)",
                                                name: "Faces.plfaces") else { return }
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
            DispatchQueue.main.async { FaceWindow.alert("Face database export", msg) }
        }
    }

    /// Name a face (store it for that person). On the faces queue.
    func name(_ f: IdentifiedFace, as name: String, source: String) -> FaceMatch {
        db.addFace(person: name, vector: f.face.vector, source: source, box: f.face.box, score: f.face.score)
        PreviewFaces.shared.forgetAll()
        App.log.info("FACES named a face (\(source.hasPrefix("/") ? "file" : source))")
        return identify(f.face, db)
    }

    /// The closest people, and a name only by the face tool's rules (distance, detection score,
    /// the bogus-face check from the landmarks).
    func identify(_ f: FoundFace, _ db: FaceDB, only: Set<String>? = nil) -> FaceMatch {
        var m = db.match(f.vector, only: only)
        if m.isMatch && !FaceRules.accept(distance: m.distance, score: f.score, eyesInside: f.landmarks.isEmpty ? nil : f.eyesInside) {
            m.isMatch = false
        }
        return m
    }
}

extension BrowserPane {
    /// Faces > Identify Faces in Selected Pictures, and the files' right-click menu: the pictures
    /// selected in this pane go to the Faces window (one per RAW+JPEG pair).
    @objc func identifyFacesInSelection(_ sender: Any?) {
        let pics = FacePictures.choose(selectedPictures.map { $0.path }, isRaw: { PhotoFormats.isRaw(Paths.lastComponent($0)) })
        guard !pics.isEmpty else { NSSound.beep(); return }
        FaceWindow.shared.analyze(paths: pics)
    }
}
