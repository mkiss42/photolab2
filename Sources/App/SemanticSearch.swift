// SemanticSearch.swift  (PhotoLab P25, after PhotoLab 1's semantic_search.py)
// Find by Description / Find Similar Pictures: the pictures of a folder (and its subfolders) ranked
// by how well they match a text or a picture, best first, in the pane's search results.
//  - What a picture looks like comes from CLIP and its thumbnail: a cached one (any size), else the
//    thumbnail is made the normal way (from another Mac of the lab when one has it). The original is
//    never read for this. The 512 numbers are remembered per Mac (ClipStore), so a folder is described
//    once; a second search there is instant.
//  - Folders are listed in bulk (FolderTreeWatch); hidden folders and packages are skipped.
//  - The ranking is shown as it improves (twice a second), the best `top` only.
// Text queries get CLIP's usual prompt ("a photo of ...") unless the text is in quotes.

import Foundation
import CoreGraphics

final class SemanticSearch {
    enum Query {
        case text(String)
        case picture(FileEntry)
    }

    static let shared = SemanticSearch()

    private(set) lazy var store: ClipStore? = ClipStore(path: Paths.join(Paths.join(App.files.cachesDir, "Clip"), "clip.sqlite"),
                                                        files: App.files)
    private let cancelFlag = AtomicInt()

    /// What a search needs that may be missing: nil = all there.
    static func missingModels(text: Bool) -> String? {
        let dir = Faces.shared.modelsDir
        if ClipEngine.modelPath(faceModels: dir) == nil { return ClipEngine.fileName }
        if text && ClipEngine.textPaths(faceModels: dir) == nil { return ClipEngine.textFileName + " and " + ClipEngine.mergesFileName }
        return nil
    }

    static func prompt(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, let f = t.first, let l = t.last, (f == "\"" && l == "\"") || (f == "\u{201C}" && l == "\u{201D}") {
            return String(t.dropFirst().dropLast())
        }
        return "a photo of " + t
    }

    func cancel() { cancelFlag.value += 1 }

    /// Runs off the main thread; `update(ranked, status, finished)` on the main thread.
    /// PhotoLab 1's threshold for text searches (score 0.20 = "20%" in the Match column).
    static let defaultMinPercent = 20

    func run(_ query: Query, root: String, subfolders: Bool, top: Int, minScore: Float? = nil,
             update: @escaping ([FileEntry], String, Bool) -> Void) {
        cancelFlag.value += 1
        let token = cancelFlag.value
        let stop = { self.cancelFlag.value != token }
        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            func say(_ r: [FileEntry], _ s: String, _ done: Bool) {
                DispatchQueue.main.async { if !stop() || done { update(r, s, done) } }
            }
            let dir = Faces.shared.modelsDir
            guard let visual = ClipEngine.modelPath(faceModels: dir) else { say([], "The CLIP model is not on this Mac.", true); return }
            // 1. The query's 512 numbers.
            let q: [Float]
            switch query {
            case .text(let t):
                guard let tp = ClipEngine.textPaths(faceModels: dir),
                    let r = ClipEngine.shared.embedText(SemanticSearch.prompt(t), model: tp.model, merges: tp.merges) else {
                    say([], "The CLIP text model could not be used: " + ClipEngine.shared.lastError, true); return
                }
                q = r.vector
            case .picture(let e):
                guard let v = self.vector(for: e, visual: visual) else {
                    say([], "That picture could not be described: " + ClipEngine.shared.lastError, true); return
                }
                q = v
            }
            if stop() { return }
            // 2. The pictures, folder by folder (bulk listings).
            var pictures: [String: [FileEntry]] = [:]
            if subfolders {
                for (f, entries) in FolderTreeWatch(root: root).scan(stop: stop) {
                    pictures[f] = entries.filter { SemanticSearch.isPicture($0) }
                }
            } else {
                pictures[root] = DirectoryReader.read(root, includeHidden: false, isCancelled: stop).entries.filter { SemanticSearch.isPicture($0) }
            }
            if stop() { return }
            let total = pictures.values.reduce(0) { $0 + $1.count }
            var byPath: [String: FileEntry] = [:]
            var scores: [String: Float] = [:]
            var missing: [FileEntry] = []
            // 3. Described before: scored at once (one query per folder).
            for (f, list) in pictures {
                var valid: [String: (Int64, Double)] = [:]
                for e in list { valid[e.path] = (e.size, e.modified); byPath[e.path] = e }
                let known = self.store?.vectors(folder: f, valid: valid) ?? [:]
                for e in list {
                    if let v = known[e.path] { scores[e.path] = ClipStore.score(q, v) } else { missing.append(e) }
                }
            }
            let fromStore = scores.count
            var lastShown = Date.distantPast
            func show(_ done: Bool) {
                let pool = minScore.map { m in scores.filter { $0.value >= m } } ?? scores
                let ranked = ClipStore.best(pool, top: top).compactMap { (p, s) -> FileEntry? in
                    guard var e = byPath[p] else { return nil }
                    e.matchDistance = max(0, Int(((1 - Double(s)) * 10000).rounded()))
                    return e
                }
                let left = total - scores.count
                let above = minScore.map { String(format: " above %.0f%%", Double($0) * 100) } ?? ""
                let status = done
                    ? "\(ranked.count) match\(ranked.count == 1 ? "" : "es")\(above) of \(scores.count) picture\(scores.count == 1 ? "" : "s") (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)"
                    : "Describing pictures\u{2026} \(scores.count) of \(total) (\(left) to go)"
                say(ranked, status, done)
                lastShown = Date()
            }
            show(missing.isEmpty)
            if missing.isEmpty { self.logDone(total, fromStore, started); return }
            // 3b. The other Macs of the lab: descriptions they hold, or the host describes its own.
            if LabNetwork.shared.isOn {
                var byFolder: [String: [FileEntry]] = [:]
                for e in missing { byFolder[Paths.parent(e.path), default: []].append(e) }
                for (_, list) in byFolder.sorted(by: { $0.key < $1.key }) {
                    if stop() { return }
                    let got = LabClip.fetch(list, stop: stop)
                    for (p, v) in got { scores[p] = ClipStore.score(q, v) }
                    if !got.isEmpty && Date().timeIntervalSince(lastShown) > 0.5 { show(false) }
                }
                missing = missing.filter { scores[$0.path] == nil }
                if missing.isEmpty { show(true); self.logDone(total, fromStore, started); return }
            }
            // 4. The rest: from their thumbnails, a few at a time (CLIP itself runs one at a time).
            missing.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            var next = 0
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: 3) { _ in
                while true {
                    lock.lock()
                    let i = next
                    next += 1
                    lock.unlock()
                    if i >= missing.count || stop() { return }
                    guard let v = self.vector(for: missing[i], visual: visual) else { continue }
                    let s = ClipStore.score(q, v)
                    lock.lock()
                    scores[missing[i].path] = s
                    let due = Date().timeIntervalSince(lastShown) > 0.5
                    lock.unlock()
                    if due { lock.lock(); show(false); lock.unlock() }
                }
            }
            if stop() { return }
            show(true)
            self.logDone(total, fromStore, started)
        }
    }

    private func logDone(_ total: Int, _ fromStore: Int, _ started: Date) {
        App.log.info("SEARCH by description: \(total) pictures, \(fromStore) described before, \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    }

    static func isPicture(_ e: FileEntry) -> Bool {
        return e.kind == .file && !e.name.hasPrefix(".") && PhotoFormats.isImage(e.name) && !PhotoFormats.isSidecar(e.name)
    }

    /// A picture's 512 numbers: remembered, else from its thumbnail (cached at any size, else made).
    func vector(for e: FileEntry, visual: String) -> [Float]? {
        if let v = store?.vectors(folder: Paths.parent(e.path), valid: [e.path: (e.size, e.modified)])[e.path] { return v }
        var im: CGImage? = nil
        if let thumbs = App.thumbs {
            for px in [512, 768, 256, 1024] {
                if let d = thumbs.get(path: e.path + "|\(px)", size: e.size, modified: e.modified), let i = ImageMeta.decodeStored(d) { im = i; break }
            }
        }
        if im == nil { im = ImageMeta.thumbnail(path: e.path, maxPixels: 256, size: e.size, modified: e.modified) }
        guard let picture = im, let v = ClipEngine.shared.embed(picture, model: visual) else { return nil }
        store?.put(e.path, size: e.size, modified: e.modified, vector: v)
        return v
    }
}

// MARK: - The pane: File > Find by Description, right-click Find Similar Pictures

import AppKit

extension BrowserPane {
    private static var semanticTop = 100

    @objc func findByDescription(_ sender: Any?) {
        guard !list.resultsMode || list.scoreResults, !VirtualPlaces.isVirtual(currentPath), !isFTP else { NSSound.beep(); return }
        if let m = SemanticSearch.missingModels(text: true) { semanticModelsMissing(m); return }
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = "AI Search"
        a.informativeText = "Describe what is in the pictures (in English), e.g. \"bride and groom outdoors\" or \"close-up of hands\". The best matches in this folder are shown first."
        let field = NSTextField(frame: NSRect(x: 0, y: 30, width: 340, height: 24))
        field.placeholderString = "what is in the picture"
        field.stringValue = UserDefaults.standard.string(forKey: "semantic.lastText") ?? ""
        let subs = NSButton(checkboxWithTitle: "Include subfolders", target: nil, action: nil)
        subs.frame = NSRect(x: 0, y: 2, width: 170, height: 20)
        subs.state = UserDefaults.standard.object(forKey: "semantic.subfolders") as? Bool == false ? .off : .on
        let topPop = NSPopUpButton(frame: NSRect(x: 180, y: 0, width: 160, height: 24))
        let tops = [50, 100, 200, 500, 2000]
        topPop.addItems(withTitles: tops.map { "Best \($0)" })
        topPop.selectItem(at: tops.firstIndex(of: BrowserPane.semanticTop) ?? 1)
        let d = UserDefaults.standard
        let minBox = NSButton(checkboxWithTitle: "Only matches above", target: nil, action: nil)
        minBox.frame = NSRect(x: 0, y: 0, width: 160, height: 20)
        minBox.state = d.object(forKey: "semantic.useMin") as? Bool == false ? .off : .on
        let minField = NSTextField(frame: NSRect(x: 162, y: 0, width: 44, height: 22))
        let savedMin = d.object(forKey: "semantic.minPercent") as? Int ?? SemanticSearch.defaultMinPercent
        minField.stringValue = "\(savedMin)"
        minField.alignment = .right
        let pct = NSTextField(labelWithString: "%  (default \(SemanticSearch.defaultMinPercent))")
        pct.frame = NSRect(x: 210, y: 2, width: 130, height: 18)
        field.frame.origin.y = 56
        subs.frame.origin.y = 28
        topPop.frame.origin.y = 26
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 82))
        box.addSubview(field); box.addSubview(subs); box.addSubview(topPop)
        box.addSubview(minBox); box.addSubview(minField); box.addSubview(pct)
        a.accessoryView = box
        a.addButton(withTitle: "Find")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: w) { [weak self] r in
            guard r == .alertFirstButtonReturn, let s = self else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            UserDefaults.standard.set(text, forKey: "semantic.lastText")
            UserDefaults.standard.set(subs.state == .on, forKey: "semantic.subfolders")
            BrowserPane.semanticTop = tops[max(0, topPop.indexOfSelectedItem)]
            let pctValue = max(0, min(100, Int(minField.stringValue.trimmingCharacters(in: .whitespaces)) ?? SemanticSearch.defaultMinPercent))
            UserDefaults.standard.set(minBox.state == .on, forKey: "semantic.useMin")
            UserDefaults.standard.set(pctValue, forKey: "semantic.minPercent")
            s.runSemantic(.text(text), title: "\u{201C}\(text)\u{201D}", subfolders: subs.state == .on,
                          minScore: minBox.state == .on ? Float(pctValue) / 100 : nil)
        }
    }

    @objc func findSimilarPictures(_ sender: Any?) {
        // alpha.165: the row's own picture (a set's representative), so the list view works like the sheet.
        let rowPic = list.selectedRowEntries().first { $0.kind == .file && PhotoFormats.isImage($0.name) && !PhotoFormats.isSidecar($0.name) }
        guard !isFTP, let e = rowPic ?? selectedPictures.first, !VirtualPlaces.isVirtual(currentPath) else { NSSound.beep(); return }
        if let m = SemanticSearch.missingModels(text: false) { semanticModelsMissing(m); return }
        let subs = UserDefaults.standard.object(forKey: "semantic.subfolders") as? Bool ?? true
        runSemantic(.picture(e), title: "like \(e.name)", subfolders: subs, root: list.resultsMode ? Paths.parent(e.path) : nil)
    }

    private func semanticModelsMissing(_ name: String) {
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = "A CLIP model is not on this Mac"
        a.informativeText = "This needs \(name). Window > AI Models shows what is missing; drop the files there to import them. Nothing was changed."
        a.addButton(withTitle: "Open AI Models")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { AIModelsWindow.show() } }
    }

    private func runSemantic(_ q: SemanticSearch.Query, title: String, subfolders: Bool, root: String? = nil, minScore: Float? = nil) {
        let scope = root ?? (list.resultsMode ? Paths.parent(selectedPictures.first?.path ?? currentPath) : currentPath)
        endSearchUI(reload: false)
        recursiveToken += 1
        recursiveRoot = nil
        list.showMatchColumn = true
        list.beginResults()
        list.scoreResults = true
        search.show(true)
        search.running = true
        window?.title = "Search: " + title
        searchStatus = "Finding pictures \(title)\u{2026}"
        overlay.isHidden = true
        updateStatus()
        let ticket = UUID().uuidString
        archiveSearchTicket = ticket
        SemanticSearch.shared.run(q, root: scope, subfolders: subfolders, top: BrowserPane.semanticTop, minScore: minScore) { [weak self] ranked, status, done in
            guard let s = self, s.archiveSearchTicket == ticket, s.list.resultsMode, s.list.scoreResults else { return }
            s.list.replaceResults(ranked)
            if s.viewMode != "list" { s.refreshGrid() }
            s.searchStatus = status
            if done {
                s.list.endResults()
                s.search.running = false
            }
            s.updateStatus()
        }
    }
}
