// PhotoLabData.swift  (PhotoLab, PLAN.md Decision Log 2026-11-30)
// File > Export PhotoLab Data / Import PhotoLab Data: one file (.photolabdata, a zip) with what a user
// set up - settings and presets (ingest, metadata templates, variables, Goodbye Drill...), workspaces,
// face databases, Goodbye Drill trainings and, ticked, the AI models (face models, CLIP) - made on the
// office Mac and opened on the road Mac. Passwords (kept in the Keychain) do not travel.
// Import shows everything that would change: new things come in; for what differs the user keeps
// theirs or takes the imported one (or keeps both, for trainings), all at once or one by one. Face
// databases are merged (their change records: nothing is lost on either side). Whatever an import
// replaces is kept first in PhotoLab's Backups folder (settings as a whole, files one by one).

import AppKit

final class PhotoLabData: NSObject {
    static let shared = PhotoLabData()
    private let queue = DispatchQueue(label: "photolab.data", qos: .userInitiated)

    private var bundleID: String { return Bundle.main.bundleIdentifier ?? "com.smp.photolab" }
    /// alpha.165: where InDesign, Acrobat and Distiller keep the user's own PDF presets (shared by Adobe's apps).
    static var pdfPresetsDir: String { return Paths.join(NSHomeDirectory(), "Library/Application Support/Adobe/Adobe PDF/Settings") }
    private var workspacesDir: String { return Paths.join(App.files.supportDir, "Workspaces") }
    private var modelsLocal: [String] {
        var out: [String] = []
        let m = Faces.shared.modelsDir
        if Sys.exists(m) { out.append(m) }
        if let c = ClipEngine.modelPath(faceModels: m) { out.append(c) }
        return out
    }

    private func size(_ p: String, top: Bool = true) -> Int64 {
        // Review #24 (alpha.125): links inside are not followed (a link counts as nothing), so a link loop
        // can't stall it; the place named itself may be a link.
        var e: Int32 = 0
        guard let st = top ? Sys.statInfo(p, &e) : Sys.lstatInfo(p, &e), !st.isSymlink else { return 0 }
        if !st.isDirectory { return st.size }
        return ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []).reduce(0) { $0 + size(Paths.join(p, $1), top: false) }
    }

    /// Review #24: true if anything inside `folder` is a symbolic link (links are never descended into).
    static func holdsLink(_ folder: String) -> Bool {
        var stack = [folder]
        while let d = stack.popLast() {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] {
                let p = Paths.join(d, n)
                var e: Int32 = 0
                guard let st = Sys.lstatInfo(p, &e) else { continue }
                if st.isSymlink { return true }
                if st.isDirectory { stack.append(p) }
            }
        }
        return false
    }

    private func mb(_ b: Int64) -> String {
        return b < 1_000_000 ? String(format: "%.0f KB", max(1, Double(b) / 1e3)) : String(format: "%.0f MB", Double(b) / 1e6)
    }

    // MARK: Export

    @objc func export(_ sender: Any?) {
        let boxes = [("Settings and presets (ingest, metadata templates, variables, File Info presets, Find and Replace recipes, Goodbye Drill, ...)", true),
                     ("Workspaces (window setups)", true), ("Face databases", true), ("Goodbye Drill trainings", true),
                     ("AI models: face models and CLIP (adds \(mb(modelsLocal.reduce(0) { $0 + size($1) })))", false),
                     ("Plugins added on this Mac, and their settings (shared with their apps)", true),
                     ("PDF presets of this Mac (.joboptions for InDesign and Acrobat: the other Mac can import them)", true)]
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        var buttons: [NSButton] = []
        for (t, on) in boxes {
            let b = NSButton(checkboxWithTitle: t, target: nil, action: nil)
            b.state = on ? .on : .off
            buttons.append(b)
            stack.addArrangedSubview(b)
        }
        stack.frame = NSRect(x: 0, y: 0, width: 520, height: CGFloat(boxes.count) * 24)
        let a = NSAlert()
        a.messageText = "Export PhotoLab Data"
        a.informativeText = "One file with what you set up on this Mac, to open on another one (File > Import PhotoLab Data). Passwords stay in this Mac's Keychain."
        a.accessoryView = stack
        a.addButton(withTitle: "Export\u{2026}")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let pick = buttons.map { $0.state == .on }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let dest = FolderChooser.saveFile(title: "Export PhotoLab Data", prompt: "Export", message: "Where the PhotoLab data file goes (a memory stick, say)",
                                                name: "PhotoLab Data \(f.string(from: Date())).\(DataTransfer.fileExtension)") else { return }
        var settings = UserDefaults.standard.persistentDomain(forName: bundleID) ?? [:]
        // alpha.97 (user): the preview's File Info presets always travel (also the built-in ones never changed).
        settings[InfoPresets.key] = InfoTemplate.encode(InfoPresets.all)
        let models = modelsLocal
        let current = Faces.shared.databaseName
        Progress.show("Exporting PhotoLab data\u{2026}")
        queue.async {
            let msg = self.doExport(dest, pick, settings: settings, models: models, currentDB: current)
            DispatchQueue.main.async { Progress.hide(); FaceWindow.alert("Export PhotoLab Data", msg) }
        }
    }

    private func doExport(_ dest: String, _ pick: [Bool], settings: [String: Any], models: [String], currentDB: String) -> String {
        let files: AppFiles = App.files
        let work = Paths.join(files.tempDir, "export-\(UUID().uuidString)")
        let root = Paths.join(work, "PhotoLab Data")
        defer { files.removeOwned(work) }
        guard files.makeDir(root) else { return "PhotoLab's temporary folder could not be written. Nothing was exported." }
        var parts: [String] = []
        do {
            if pick[0] {
                let s = DataTransfer.exportable(settings)
                let d = try PropertyListSerialization.data(fromPropertyList: s, format: .binary, options: 0)
                guard files.writeData(d, to: Paths.join(root, "settings.plist")) else { throw FileOpError.refused("settings") }
                parts.append("\(s.count) settings")
            }
            if pick[1], Sys.exists(workspacesDir) {
                _ = try App.ops.copyVerified(workspacesDir, to: Paths.join(root, "Workspaces"))
                parts.append("workspaces")
            }
            if pick[2] {
                _ = files.makeDir(Paths.join(root, "Faces"))
                var n = 0
                for f in files.list(files.facesDir) where f.hasSuffix(".sqlite") {
                    let name = f == FaceDB.fileName ? "faces" : String(f.dropLast(7))
                    let db = name == currentDB ? Faces.shared.db : FaceDB(path: Paths.join(files.facesDir, f), origin: Faces.shared.origin, files: files)
                    guard files.writeText(db.exportText(), to: Paths.join(Paths.join(root, "Faces"), name + "." + FaceDB.exchangeExtension)) else { throw FileOpError.refused("face database \(name)") }
                    n += 1
                }
                parts.append("\(n) face database\(n == 1 ? "" : "s")")
            }
            if pick[3], Sys.exists(TrainingStore.dir) {
                _ = try App.ops.copyVerified(TrainingStore.dir, to: Paths.join(root, "Goodbye"))
                parts.append("\(TrainingStore.all().count) trainings")
            }
            if pick.count > 5, pick[5] {
                // The plugins themselves, and the files they keep with their apps (named relative to the
                // home folder: the other Mac's home is elsewhere).
                let pd = Paths.join(root, "Plugins")
                _ = files.makeDir(pd)
                var n = 0
                for p in PluginStore.shared.list() { _ = try App.ops.copyVerified(p.path, to: Paths.join(pd, Paths.lastComponent(p.path))); n += 1 }
                let dd = Paths.join(root, "PluginData")
                _ = files.makeDir(dd)
                var index: [[String: String]] = []
                let home = NSHomeDirectory()
                for (dir, names) in files.sharedTools where dir.hasPrefix(home + "/") {
                    for name in names.sorted() {
                        let src = Paths.join(dir, name)
                        guard Sys.exists(src) else { continue }
                        let stored = "\(index.count)-" + name
                        _ = try App.ops.copyVerified(src, to: Paths.join(dd, stored))
                        index.append(["dir": String(dir.dropFirst(home.count + 1)), "name": name, "stored": stored])
                    }
                }
                // alpha.114: plugin folders (InstaBinder's custom layouts): their files as they are
                for dir in files.sharedToolFolders where dir.hasPrefix(home + "/") {
                    for name in files.list(dir).sorted() where !name.hasPrefix(".") {
                        let src = Paths.join(dir, name)
                        var e: Int32 = 0
                        guard let i = Sys.lstatInfo(src, &e), i.isRegular else { continue }
                        let stored = "\(index.count)-" + name
                        _ = try App.ops.copyVerified(src, to: Paths.join(dd, stored))
                        index.append(["dir": String(dir.dropFirst(home.count + 1)), "name": name, "stored": stored, "file": "1"])
                    }
                }
                let id = try JSONSerialization.data(withJSONObject: index)
                guard files.writeData(id, to: Paths.join(dd, "index.json")) else { throw FileOpError.refused("plugin data") }
                parts.append("\(n) plugin\(n == 1 ? "" : "s") and \(index.count) plugin settings file\(index.count == 1 ? "" : "s")")
            }
            if pick.count > 6, pick[6] {
                // alpha.165 (user): this Mac's own PDF presets, as files - InDesign and Acrobat can only use presets
                // installed on the Mac that exports; the other Mac chooses at import which to bring in.
                let src = PhotoLabData.pdfPresetsDir
                let names = files.list(src).filter { $0.lowercased().hasSuffix(".joboptions") && !$0.hasPrefix(".") }.sorted()
                if !names.isEmpty {
                    let pd = Paths.join(root, "PDFPresets")
                    _ = files.makeDir(pd)
                    for n in names {
                        var e: Int32 = 0
                        guard let st = Sys.lstatInfo(Paths.join(src, n), &e), st.isRegular else { continue }
                        _ = try App.ops.copyVerified(Paths.join(src, n), to: Paths.join(pd, n))
                    }
                    parts.append("\(names.count) PDF preset\(names.count == 1 ? "" : "s")")
                }
            }
            if pick[4], !models.isEmpty {
                let md = Paths.join(root, "Models")
                _ = files.makeDir(md)
                for m in models { _ = try App.ops.copyVerified(m, to: Paths.join(md, Paths.lastComponent(m))) }
                parts.append("the AI models")
            }
            let man: [String: Any] = ["photolab-data": DataTransfer.formatVersion, "app": App.version, "created": Date().timeIntervalSince1970]
            let md = try JSONSerialization.data(withJSONObject: man)
            guard files.writeData(md, to: Paths.join(root, "manifest.json")) else { throw FileOpError.refused("manifest") }
            let zip = Paths.join(files.tempDir, "export-\(UUID().uuidString).zip")
            defer { files.removeOwned(zip) }
            guard files.zipOwned(root, to: zip) else { return "The file could not be packed. Nothing was exported." }
            let final = try App.ops.copyVerified(zip, to: dest)
            App.log.info("DATA export: \(parts.joined(separator: ", "))")
            return "Saved as \(Paths.lastComponent(final)) and checked: " + parts.joined(separator: ", ") + "."
        } catch {
            return "Not exported: \(error). Nothing was changed on this Mac."
        }
    }

    // MARK: Import

    /// One thing an import would bring.
    final class Item {
        enum Choice: Int { case take = 0, keep = 1, both = 2 }
        let kind: String
        let name: String
        let status: DataTransfer.Status
        let here: String
        let imported: String
        let canKeepBoth: Bool
        var choice: Choice
        let apply: (Choice) throws -> String?
        init(kind: String, name: String, status: DataTransfer.Status, here: String, imported: String, canKeepBoth: Bool = false,
             apply: @escaping (Choice) throws -> String?) {
            self.kind = kind; self.name = name; self.status = status; self.here = here; self.imported = imported
            self.canKeepBoth = canKeepBoth; self.apply = apply
            choice = status == .different && kind != "Face database" ? .keep : .take
        }
    }

    @objc func importData(_ sender: Any?) {
        guard let path = FolderChooser.chooseFiles(title: "Import PhotoLab Data", prompt: "Import",
                                                   message: "Choose a PhotoLab data file (.\(DataTransfer.fileExtension), made by File > Export PhotoLab Data)",
                                                   types: [DataTransfer.fileExtension]).first else { return }
        Progress.show("Opening the PhotoLab data file\u{2026}")
        queue.async {
            let work = Paths.join(App.files.tempDir, "import-\(UUID().uuidString)")
            guard App.files.unzipToOwned(path, into: work) else {
                App.files.removeOwned(work)
                DispatchQueue.main.async { Progress.hide(); FaceWindow.alert("That file could not be opened", "Nothing was changed.") }
                return
            }
            // Review #24 (alpha.125): PhotoLab never makes links in these files; one that has any is refused
            // (a link could lead outside what was unpacked).
            if PhotoLabData.holdsLink(work) {
                App.files.removeOwned(work)
                DispatchQueue.main.async { Progress.hide(); FaceWindow.alert("That PhotoLab data file can\u{2019}t be used", "It holds links to other places, which PhotoLab data files never do. Nothing was changed.") }
                return
            }
            let root = Sys.exists(Paths.join(work, "PhotoLab Data/manifest.json")) ? Paths.join(work, "PhotoLab Data") : work
            guard let md = FileManager.default.contents(atPath: Paths.join(root, "manifest.json")),
                  let man = try? JSONSerialization.jsonObject(with: md) as? [String: Any], man["photolab-data"] != nil else {
                App.files.removeOwned(work)
                DispatchQueue.main.async { Progress.hide(); FaceWindow.alert("That is not a PhotoLab data file", "Nothing was changed.") }
                return
            }
            let items = self.plan(root)
            DispatchQueue.main.async {
                Progress.hide()
                ImportWindow.show(items: items, from: man["app"] as? String ?? "?", work: work)
            }
        }
    }

    /// Backups of what an import replaces: Backups/<date time>/.
    private lazy var backupDir: String = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return Paths.join(Paths.join(App.files.supportDir, "Backups"), "Before import " + f.string(from: Date()))
    }()

    private func backup(_ path: String, as rel: String) throws {
        let dst = Paths.join(backupDir, rel)
        try App.ops.ensureFolders(Paths.parent(dst))
        _ = try App.ops.copyVerified(path, to: dst)
    }

    private func same(_ a: String, _ b: String) -> Bool {
        return FileManager.default.contentsEqual(atPath: a, andPath: b)
    }

    /// What the import would change (off the main thread).
    private func plan(_ root: String) -> [Item] {
        var items: [Item] = []
        let files: AppFiles = App.files
        // Settings, key by key.
        if let d = FileManager.default.contents(atPath: Paths.join(root, "settings.plist")),
           let imp = (try? PropertyListSerialization.propertyList(from: d, options: [], format: nil)) as? [String: Any] {
            let local = UserDefaults.standard.persistentDomain(forName: bundleID) ?? [:]
            var backedUp = false
            for (k, st) in DataTransfer.compare(local: local, imported: imp) where st != .same && k != InfoPresets.key && k != FindReplaceRecipes.key
                && !k.hasPrefix("labShared.") {
                let v = imp[k]
                items.append(Item(kind: DataTransfer.group(k), name: k, status: st, here: DataTransfer.describe(local[k]), imported: DataTransfer.describe(v)) { ch in
                    guard ch == .take else { return nil }
                    if !backedUp {
                        // All of this Mac's settings, once, before the first one is changed.
                        let all = UserDefaults.standard.persistentDomain(forName: self.bundleID) ?? [:]
                        let data = try PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0)
                        let tmp = Paths.join(files.tempDir, "settings-\(UUID().uuidString).plist")
                        guard files.writeData(data, to: tmp) else { throw FileOpError.refused("settings backup") }
                        defer { files.removeOwned(tmp) }
                        try self.backup(tmp, as: "settings.plist")
                        backedUp = true
                    }
                    UserDefaults.standard.set(v, forKey: k)
                    return "setting"
                })
            }
        }
        // alpha.97: File Info presets one by one (new ones added; a different one of the same name: keep
        // mine, take the imported one, or keep both).
        if let d = FileManager.default.contents(atPath: Paths.join(root, "settings.plist")),
           let imp = (try? PropertyListSerialization.propertyList(from: d, options: [], format: nil)) as? [String: Any],
           imp[InfoPresets.key] != nil {
            let mine = InfoPresets.all
            var presetsBackedUp = false
            for p in InfoTemplate.decode(imp[InfoPresets.key]) {
                let here = mine.first { $0.name == p.name }
                if here == p { continue }
                items.append(Item(kind: "File Info preset", name: p.name, status: here == nil ? .new : .different,
                                  here: here.map { DataTransfer.describe($0.text) } ?? "-", imported: DataTransfer.describe(p.text), canKeepBoth: true) { ch in
                    switch ch {
                    case .keep: return nil
                    case .take:
                        if here != nil && !presetsBackedUp {
                            // This Mac's presets, once, before the first one is replaced.
                            let data = try PropertyListSerialization.data(fromPropertyList: InfoTemplate.encode(InfoPresets.all), format: .xml, options: 0)
                            let tmp = Paths.join(files.tempDir, "fileinfo-\(UUID().uuidString).plist")
                            guard files.writeData(data, to: tmp) else { throw FileOpError.refused("File Info presets backup") }
                            defer { files.removeOwned(tmp) }
                            try self.backup(tmp, as: "File Info presets.plist")
                            presetsBackedUp = true
                        }
                        InfoPresets.importPreset(p, keepBoth: false)
                    case .both: InfoPresets.importPreset(p, keepBoth: true)
                    }
                    return "File Info preset"
                })
            }
        }
        // alpha.127: Find and Replace recipes one by one, as the File Info presets.
        if let d = FileManager.default.contents(atPath: Paths.join(root, "settings.plist")),
           let imp = (try? PropertyListSerialization.propertyList(from: d, options: [], format: nil)) as? [String: Any],
           imp[FindReplaceRecipes.key] != nil {
            let mine = FindReplaceRecipes.own
            var recipesBackedUp = false
            for r in FindReplaceRecipes.decode(imp[FindReplaceRecipes.key]) {
                let here = mine.first { $0.name == r.name }
                if here == r { continue }
                items.append(Item(kind: "Find and Replace recipe", name: r.name, status: here == nil ? .new : .different,
                                  here: here.map { DataTransfer.describe(FindReplaceRecipes.describe($0.steps)) } ?? "-",
                                  imported: DataTransfer.describe(FindReplaceRecipes.describe(r.steps)), canKeepBoth: true) { ch in
                    switch ch {
                    case .keep: return nil
                    case .take:
                        if here != nil && !recipesBackedUp {
                            // This Mac's recipes, once, before the first one is replaced.
                            let data = try PropertyListSerialization.data(fromPropertyList: FindReplaceRecipes.encode(FindReplaceRecipes.own), format: .xml, options: 0)
                            let tmp = Paths.join(files.tempDir, "findreplace-\(UUID().uuidString).plist")
                            guard files.writeData(data, to: tmp) else { throw FileOpError.refused("Find and Replace recipes backup") }
                            defer { files.removeOwned(tmp) }
                            try self.backup(tmp, as: "Find and Replace recipes.plist")
                            recipesBackedUp = true
                        }
                        FindReplaceRecipes.own = FindReplaceRecipes.merge(r, into: FindReplaceRecipes.own, keepBoth: false)
                    case .both:
                        FindReplaceRecipes.own = FindReplaceRecipes.merge(r, into: FindReplaceRecipes.own, keepBoth: true)
                    }
                    return "Find and Replace recipe"
                })
            }
        }
        // alpha.165: the lab's shared lists (InstaBinder's caption presets) one by one; what is brought in is a change
        // made here, so it goes to the other Macs of the lab network too.
        if let d = FileManager.default.contents(atPath: Paths.join(root, "settings.plist")),
           let imp = (try? PropertyListSerialization.propertyList(from: d, options: [], format: nil)) as? [String: Any] {
            for c in LabShared.collections.sorted() {
                let mine = LabSharedStore.shared.records(c)
                for r in LabShared.decode(imp[LabSharedStore.key(c)]) where !r.deleted {
                    let here = mine.first { $0.id == r.id && !$0.deleted }
                    if here?.json == r.json { continue }
                    let name = (r.object?["name"] as? String) ?? r.id
                    let kind = c == "instabinder.captions" ? "InstaBinder caption preset" : "Shared list item"
                    items.append(Item(kind: kind, name: name, status: here == nil ? .new : .different,
                                      here: here.map { DataTransfer.describe($0.json) } ?? "-", imported: DataTransfer.describe(r.json), canKeepBoth: true) { ch in
                        switch ch {
                        case .keep: return nil
                        case .take: LabSharedStore.shared.put(c, id: r.id, json: r.json)
                        case .both:
                            var o = r.object ?? [:]
                            let names = Set(LabSharedStore.shared.records(c).compactMap { ($0.object?["name"] as? String)?.lowercased() })
                            o["name"] = DataTransfer.importedName(name, taken: names)
                            guard let jd = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]),
                                  let js = String(data: jd, encoding: .utf8) else { throw FileOpError.refused("caption preset") }
                            LabSharedStore.shared.put(c, id: "p" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased(), json: js)
                        }
                        return kind
                    })
                }
            }
        }
        // Face databases: merged.
        let fdir = Paths.join(root, "Faces")
        for f in files.list(fdir) where f.hasSuffix("." + FaceDB.exchangeExtension) {
            let name = String(f.dropLast(FaceDB.exchangeExtension.count + 1))
            guard Faces.validDatabaseName(name), let recs = FaceDB.records(fromFile: Paths.join(fdir, f)) else { continue }
            let exists = Sys.exists(Faces.databasePath(name))
            items.append(Item(kind: "Face database", name: name, status: exists ? .different : .new,
                              here: exists ? "here: merged with the imported one" : "-", imported: "\(recs.count) changes") { ch in
                guard ch != .keep else { return nil }
                let db = name == Faces.shared.databaseName ? Faces.shared.db : FaceDB(path: Faces.databasePath(name), origin: Faces.shared.origin, files: files)
                let n = db.merge(records: recs)
                App.log.info("DATA import: face database merged, \(n) new changes")
                return "face database (\(n) new changes)"
            })
        }
        // Goodbye Drill trainings.
        let gdir = Paths.join(root, "Goodbye")
        for f in files.list(gdir) where f.hasSuffix(".json") {
            guard let t = TrainingStore.load(Paths.join(gdir, f)) else { continue }
            let mine = TrainingStore.named(t.name)
            if mine == t { continue }
            items.append(Item(kind: "Goodbye training", name: t.name, status: mine == nil ? .new : .different,
                              here: mine.map { "\($0.examples.count) bad faces" } ?? "-", imported: "\(t.examples.count) bad faces", canKeepBoth: true) { ch in
                switch ch {
                case .keep: return nil
                case .take:
                    if mine != nil { try self.backup(Paths.join(TrainingStore.dir, TrainingStore.fileName(t.name)), as: "Goodbye/" + TrainingStore.fileName(t.name)) }
                    TrainingStore.save(t)
                case .both:
                    var t2 = t
                    t2.name = DataTransfer.importedName(t.name, taken: Set(TrainingStore.all().map { $0.name.lowercased() }))
                    TrainingStore.save(t2)
                }
                return "training"
            })
        }
        // alpha.172: the faces taught to the Goodbye Drill; only those this Mac has not judged itself.
        let edir = Paths.join(gdir, "Examples")
        let newFaces = GoodbyeExampleStore.missing(from: edir)
        if !newFaces.isEmpty {
            items.append(Item(kind: "Goodbye Drill faces", name: "taught faces", status: .new, here: "\(GoodbyeExampleStore.all().count)",
                              imported: "\(newFaces.count) new") { ch in
                guard ch == .take else { return nil }
                return "\(GoodbyeExampleStore.take(from: edir)) taught faces"
            })
        }
        // Workspaces, file by file.
        let wdir = Paths.join(root, "Workspaces")
        for f in files.list(wdir) where !f.hasPrefix(".") {
            let src = Paths.join(wdir, f), here = Paths.join(workspacesDir, f)
            let exists = Sys.exists(here)
            if exists && same(src, here) { continue }
            items.append(Item(kind: "Workspace", name: f, status: exists ? .different : .new, here: exists ? "here" : "-", imported: "imported") { ch in
                guard ch == .take else { return nil }
                if exists {
                    try self.backup(here, as: "Workspaces/" + f)
                    let aside = Paths.join(files.tempDir, "replaced-\(UUID().uuidString)")
                    guard files.moveOwned(here, aside) else { throw FileOpError.refused("workspace \(f)") }
                    files.removeOwned(aside)
                }
                try App.ops.ensureFolders(self.workspacesDir)
                _ = try App.ops.copyVerified(src, to: here)
                return "workspace"
            })
        }
        // Plugins: added like Plugins > Add Plugin (a newer or other version replaces the one here; it goes
        // to the Trash).
        let pdir = Paths.join(root, "Plugins")
        let pluginsHere = PluginStore.shared.list()
        var pluginsAdded = false
        for f in files.list(pdir) where f.lowercased().hasSuffix("." + PluginProtocol.fileExtension) {
            let src = Paths.join(pdir, f)
            guard let m = PluginProtocol.readManifest(bundle: src), m.incompatibility == nil else { continue }
            let mine = pluginsHere.first { $0.manifest.id == m.id }
            if let mine = mine, mine.manifest.version == m.version { continue }
            items.append(Item(kind: "Plugin", name: m.name, status: mine == nil ? .new : .different,
                              here: mine.map { "version \($0.manifest.version)" } ?? "-", imported: "version \(m.version)") { ch in
                guard ch == .take else { return nil }
                if let old = mine {
                    let t = App.ops.trash([old.path])
                    if let f = t.failed.first { throw f.error }
                }
                try App.ops.ensureFolders(PluginStore.shared.folder)
                let dest = try App.ops.copyVerified(src, to: Paths.join(PluginStore.shared.folder, f))
                _ = files.clearQuarantine(dest)
                if !pluginsAdded {
                    pluginsAdded = true
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .photoLabPluginsChanged, object: nil) }
                }
                return "plugin"
            })
        }
        // The plugins' settings files (only the ones PhotoLab writes for plugins; the old one is backed up).
        let ddir = Paths.join(root, "PluginData")
        if let d = FileManager.default.contents(atPath: Paths.join(ddir, "index.json")),
           let index = (try? JSONSerialization.jsonObject(with: d)) as? [[String: String]] {
            for e in index {
                guard let rel = e["dir"], let name = e["name"], let stored = e["stored"], !rel.contains(".."), !stored.contains("/") else { continue }
                let src = Paths.join(ddir, stored)
                let here = Paths.join(Paths.join(NSHomeDirectory(), rel), name)
                if e["file"] == "1" {
                    // alpha.114: a plugin folder's file: brought in only when this Mac does not have it (never replaced)
                    let folder = Paths.join(NSHomeDirectory(), rel)
                    guard files.sharedToolFolders.contains(folder), !name.contains("/"), !name.hasPrefix("."), !Sys.exists(here) else { continue }
                    items.append(Item(kind: "Plugin files", name: Paths.lastComponent(rel) + " / " + name, status: .new, here: "-", imported: mb(size(src))) { ch in
                        guard ch == .take else { return nil }
                        try App.ops.ensureFolders(folder)
                        _ = try App.ops.copyVerified(src, to: here)
                        return "plugin file"
                    })
                    continue
                }
                let exists = Sys.exists(here)
                if exists && same(src, here) { continue }
                guard let text = try? String(contentsOfFile: src, encoding: .utf8) else { continue }
                items.append(Item(kind: "Plugin settings", name: Paths.lastComponent(rel) + " / " + name, status: exists ? .different : .new,
                                  here: exists ? mb(size(here)) : "-", imported: mb(size(src))) { ch in
                    guard ch == .take else { return nil }
                    if exists { try self.backup(here, as: "PluginData/" + Paths.lastComponent(rel) + "/" + name) }
                    guard files.writeSharedToolText(text, to: here) else { throw FileOpError.refused("plugin settings \(name)") }
                    return "plugin settings file"
                })
            }
        }
        // alpha.165 (user): PDF presets (.joboptions) of the other Mac - each one: bring it in, keep this Mac's, or both
        // (the imported one under "<name> (imported)"). What a "take" replaces goes to the Trash after a backup.
        let ppdir = Paths.join(root, "PDFPresets")
        let adobe = PhotoLabData.pdfPresetsDir
        for f in files.list(ppdir) where f.lowercased().hasSuffix(".joboptions") && !f.hasPrefix(".") && !f.contains("/") {
            let src = Paths.join(ppdir, f), here = Paths.join(adobe, f)
            let exists = Sys.exists(here)
            if exists && same(src, here) { continue }
            let name = String(f.dropLast(".joboptions".count))
            items.append(Item(kind: "PDF preset", name: name, status: exists ? .different : .new,
                              here: exists ? "this Mac's" : "-", imported: mb(size(src)), canKeepBoth: true) { ch in
                switch ch {
                case .keep: return nil
                case .take:
                    if exists {
                        try self.backup(here, as: "PDF presets/" + f)
                        let t = App.ops.trash([here])
                        if let fail = t.failed.first { throw fail.error }
                    }
                    try App.ops.ensureFolders(adobe)
                    _ = try App.ops.copyVerified(src, to: here)
                case .both:
                    let taken = Set(files.list(adobe).map { ($0 as NSString).deletingPathExtension.lowercased() })
                    try App.ops.ensureFolders(adobe)
                    _ = try App.ops.copyVerified(src, to: Paths.join(adobe, DataTransfer.importedName(name, taken: taken) + ".joboptions"))
                }
                return "PDF preset"
            })
        }
        // AI models: into PhotoLab's own folders when this Mac has none (or the user takes them).
        let mdir = Paths.join(root, "Models")
        for f in files.list(mdir) where !f.hasPrefix(".") {
            let src = Paths.join(mdir, f)
            let isClip = f == ClipEngine.fileName
            let localModels = Faces.shared.modelsDir
            let here = isClip ? (ClipEngine.modelPath(faceModels: localModels) ?? Paths.join(Paths.join(files.supportDir, "Models"), f))
                              : (Sys.exists(Paths.join(localModels, "det_10g.onnx")) ? localModels : Paths.join(files.facesDir, f))
            let exists = Sys.exists(here)
            if exists && size(src) == size(here) { continue }
            items.append(Item(kind: "AI model", name: f, status: exists ? .different : .new, here: exists ? mb(size(here)) : "-", imported: mb(size(src))) { ch in
                guard ch == .take else { return nil }
                // Models are big: the imported ones go next to them under a new name rather than over them.
                try App.ops.ensureFolders(Paths.parent(here))
                let final = try App.ops.copyVerified(src, to: exists ? Paths.join(Paths.parent(here), "imported " + f) : here)
                if !isClip && (!exists || !Sys.exists(Paths.join(localModels, "det_10g.onnx"))) { Faces.shared.modelsDir = final }
                return "AI model"
            })
        }
        return items
    }

    /// Applies the choices (off the main thread). Returns the closing message.
    func apply(_ items: [Item]) -> String {
        var done: [String: Int] = [:], failed: [String] = []
        for it in items {
            do {
                if let what = try it.apply(it.choice) { done[what.components(separatedBy: " (").first ?? what, default: 0] += 1 }
            } catch {
                failed.append("\(it.kind) \(it.name): \(error)")
            }
        }
        App.log.info("DATA import: \(done.values.reduce(0, +)) applied, \(failed.count) failed")
        var msg = done.isEmpty ? "Nothing was changed." : "Brought in: " + done.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)\($0.value == 1 ? "" : "s")" }.joined(separator: ", ") + "."
        if done["setting"] != nil { msg += " Some settings take effect when PhotoLab is started again." }
        if !failed.isEmpty { msg += "\n\nNot brought in (nothing was lost):\n" + failed.prefix(8).joined(separator: "\n") }
        return msg
    }

    /// A small "working" panel.
    enum Progress {
        private static var panel: NSPanel?
        static func show(_ text: String) {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 70), styleMask: [.titled], backing: .buffered, defer: false)
            p.title = "PhotoLab"
            let s = NSProgressIndicator(frame: NSRect(x: 20, y: 25, width: 20, height: 20))
            s.style = .spinning
            s.startAnimation(nil)
            let t = NSTextField(labelWithString: text)
            t.frame = NSRect(x: 52, y: 26, width: 250, height: 18)
            p.contentView?.addSubview(s)
            p.contentView?.addSubview(t)
            p.center()
            p.orderFront(nil)
            panel = p
        }
        static func hide() { panel?.orderOut(nil); panel = nil }
    }
}

/// What an import would change, and the user's choice for each.
final class ImportWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: ImportWindow?
    private var items: [PhotoLabData.Item] = []
    private var work = ""
    private let table = NSTableView()

    static func show(items: [PhotoLabData.Item], from version: String, work: String) {
        guard !items.isEmpty else {
            App.files.removeOwned(work)
            FaceWindow.alert("Nothing to import", "Everything in that file is already the same here.")
            return
        }
        let w = ImportWindow()
        w.items = items
        w.work = work
        w.window?.title = "Import PhotoLab Data (made by PhotoLab \(version))"
        w.table.reloadData()
        current = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let c = window?.contentView else { return }
        let head = NSTextField(wrappingLabelWithString: "New things come in. Where the imported one differs from what is here, choose: keep mine, take the imported one (yours is kept in PhotoLab's Backups folder first), or keep both. Face databases are merged: nothing is lost on either side.")
        for (id, title, w) in [("do", "Do", 150.0), ("kind", "Kind", 120.0), ("name", "Item", 220.0), ("here", "Here", 160.0), ("imp", "Imported", 160.0)] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = CGFloat(w)
            table.addTableColumn(col)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        let sc = NSScrollView()
        sc.documentView = table
        sc.hasVerticalScroller = true
        sc.borderType = .bezelBorder
        let keepAll = NSButton(title: "Keep Mine for All Different", target: self, action: #selector(keepAll(_:)))
        let takeAll = NSButton(title: "Take Imported for All", target: self, action: #selector(takeAll(_:)))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        let go = NSButton(title: "Import", target: self, action: #selector(go(_:)))
        go.keyEquivalent = "\r"
        for b in [keepAll, takeAll, cancel, go] { b.bezelStyle = .rounded }
        for v in [head, sc, keepAll, takeAll, cancel, go] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: c.topAnchor, constant: 10), head.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 10),
            head.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -10),
            sc.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 8), sc.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 10),
            sc.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -10),
            keepAll.topAnchor.constraint(equalTo: sc.bottomAnchor, constant: 8), keepAll.leadingAnchor.constraint(equalTo: sc.leadingAnchor),
            takeAll.centerYAnchor.constraint(equalTo: keepAll.centerYAnchor), takeAll.leadingAnchor.constraint(equalTo: keepAll.trailingAnchor, constant: 6),
            go.centerYAnchor.constraint(equalTo: keepAll.centerYAnchor), go.trailingAnchor.constraint(equalTo: sc.trailingAnchor),
            cancel.centerYAnchor.constraint(equalTo: keepAll.centerYAnchor), cancel.trailingAnchor.constraint(equalTo: go.leadingAnchor, constant: -6),
            keepAll.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -10),
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let it = items[row]
        switch tableColumn?.identifier.rawValue {
        case "do"?:
            let p = NSPopUpButton()
            p.controlSize = .small
            if it.status == .new {
                p.addItems(withTitles: ["Bring in", "Leave out"])
                p.selectItem(at: it.choice == .take ? 0 : 1)
            } else {
                p.addItems(withTitles: it.kind == "Face database" ? ["Merge", "Leave out"] : ["Take imported", "Keep mine"] + (it.canKeepBoth ? ["Keep both"] : []))
                p.selectItem(at: it.choice.rawValue)
            }
            p.tag = row
            p.target = self
            p.action = #selector(choice(_:))
            return p
        case "kind"?: return label(it.kind + (it.status == .new ? " (new)" : ""))
        case "name"?: return label(it.name)
        case "here"?: return label(it.here)
        default: return label(it.imported)
        }
    }

    private func label(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.lineBreakMode = .byTruncatingMiddle
        t.toolTip = s
        return t
    }

    @objc private func choice(_ sender: NSPopUpButton) {
        guard sender.tag < items.count else { return }
        items[sender.tag].choice = PhotoLabData.Item.Choice(rawValue: sender.indexOfSelectedItem) ?? .keep
    }

    @objc private func keepAll(_ sender: Any?) { for it in items where it.status == .different && it.kind != "Face database" { it.choice = .keep }; table.reloadData() }
    @objc private func takeAll(_ sender: Any?) { for it in items { it.choice = .take }; table.reloadData() }

    @objc private func cancel(_ sender: Any?) { window?.performClose(nil) }

    @objc private func go(_ sender: Any?) {
        let its = items
        items = []
        window?.orderOut(nil)
        PhotoLabData.Progress.show("Importing PhotoLab data\u{2026}")
        DispatchQueue.global(qos: .userInitiated).async {
            let msg = PhotoLabData.shared.apply(its)
            DispatchQueue.main.async {
                PhotoLabData.Progress.hide()
                FaceWindow.alert("Import PhotoLab Data", msg)
                GoodbyeDrillWindow.trainingsChanged()
                self.window?.close()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        App.files.removeOwned(work)
        ImportWindow.current = nil
    }
}
