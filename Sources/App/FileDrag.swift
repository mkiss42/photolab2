// FileDrag.swift
// Drag and drop of files: from the list, the thumbnail grid and Finder, onto folders in the list or
// grid, onto the empty part of any pane (= that pane's folder) and onto sidebar places.
//
// Finder rules: same drive = move, other drive = copy, Option = copy, Command = move.
// Every drop goes through BrowserPane.transfer, the same verified, never-overwriting copy / move as
// Paste (name clashes are asked about; cross-drive moves keep the copy, verify it, then Trash the
// original). Dropping a folder onto itself or into its own subfolder is refused before anything starts.

import AppKit

extension Notification.Name {
    /// userInfo["folders"]: [String] folders whose contents changed (panes showing them reload).
    static let findFoldersChanged = Notification.Name("FindFoldersChanged")
    /// alpha.31: items were moved away (userInfo "paths": where they were). Panes showing them take
    /// them off at once; the reload that follows reads the folder again.
    static let findItemsMoved = Notification.Name("FindItemsMoved")
}

enum FileDrag {
    /// alpha.76 (user): what a drag out of PhotoLab offers other apps - Finder then copies to another volume
    /// or a share and moves on the same volume (as its own drags do); never an alias by default.
    static let toOtherApps: NSDragOperation = [.copy, .move, .generic]

    /// alpha.90: the files on a drag's pasteboard (after it ended - e.g. on the Dock's Trash).
    static func pathsOnPasteboard(_ pb: NSPasteboard) -> [String] {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        var out: [String] = []
        for u in (pb.readObjects(forClasses: [NSURL.self], options: opts) as? [URL]) ?? [] where !out.contains(u.path) { out.append(u.path) }
        let list = namesList(pb)
        return list.count > out.count ? list : out
    }

    // MARK: Big drags (alpha.97b, user: 1,000+ files were still slow to start dragging)

    /// From this many files on, a drag carries one picture - a small stack of grey sheets with the count in
    /// white on red - instead of an item for every file. AppKit then animates one item, not a thousand;
    /// every file still goes on the pasteboard (file URLs and the file-names list), so Finder and other apps
    /// get them all.
    static let bigDragFrom = 20

    static func stackImage(count: Int) -> NSImage {
        let w: CGFloat = 84, h: CGFloat = 84
        return NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
            for k in (0..<3).reversed() {
                let o = CGFloat(k) * 6
                let r = NSRect(x: 8 + o, y: 8 + o, width: 52, height: 52)
                let p = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
                NSColor(white: 0.62 + CGFloat(k) * 0.08, alpha: 0.95).setFill()
                p.fill()
                NSColor(white: 0.35, alpha: 0.9).setStroke()
                p.lineWidth = 1
                p.stroke()
            }
            let text = NSAttributedString(string: count < 100_000 ? "\(count)" : "99999+",
                                          attributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.white])
            let tw = text.size().width
            let bw = max(24, tw + 14)
            let badge = NSRect(x: w - bw - 1, y: h - 25, width: bw, height: 24)
            NSColor(red: 0.88, green: 0.13, blue: 0.13, alpha: 1).setFill()
            NSBezierPath(roundedRect: badge, xRadius: 12, yRadius: 12).fill()
            text.draw(at: NSPoint(x: badge.midX - tw / 2, y: badge.minY + 4))
            return true
        }
    }

    /// The one dragging item of a big drag (the first file), its picture centred on `p`.
    static func bigDragItem(_ paths: [String], at p: NSPoint) -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: NSURL(fileURLWithPath: paths[0]))
        let img = stackImage(count: paths.count)
        item.setDraggingFrame(NSRect(x: p.x - 16, y: p.y - img.size.height + 16, width: img.size.width, height: img.size.height), contents: img)
        return item
    }

    /// The other files of a big drag, put on its pasteboard (as file URLs and as the file-names list).
    /// alpha.103 (user: 1,433 files still took ~13 s before the drag moved, though PhotoLab had them on the
    /// pasteboard in 0.4 s - macOS and other apps were reading 1,433 separate items): from this many files,
    /// the drag carries one item whose file-names list holds them all (the form Finder and older apps
    /// read; drops inside PhotoLab read it too - see readPaths).
    static let listOnlyFrom = 200

    static func addRest(_ pb: NSPasteboard, _ paths: [String]) {
        if paths.count > 1 && paths.count < listOnlyFrom { _ = pb.writeObjects(paths.dropFirst().map { NSURL(fileURLWithPath: $0) }) }
        addFilenames(pb, paths)
    }

    /// The file-names list of a drag, when it holds more than its file URLs (a big drag).
    static func namesList(_ pb: NSPasteboard) -> [String] {
        guard pb.types?.contains(filenamesType) == true else { return [] }
        return (pb.propertyList(forType: filenamesType) as? [String]) ?? []
    }

    /// The older "list of file paths" form some apps still read (VLC and other long-lived apps; Finder
    /// puts it on every drag too). 0.17.3: added next to the file URLs. `paths` nil: taken from the URLs.
    static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    static func addFilenames(_ pb: NSPasteboard, _ paths: [String]?) {
        let list: [String]
        if let p = paths {
            list = p
        } else {
            let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
            list = (pb.readObjects(forClasses: [NSURL.self], options: opts) as? [URL])?.map { $0.path } ?? []
        }
        guard !list.isEmpty else { return }
        _ = pb.addTypes([filenamesType], owner: nil)
        _ = pb.setPropertyList(list, forType: filenamesType)
    }

    /// alpha.84: CommDrag.type too - a path dragged out of Comm turns a pane to it (no file is copied or moved).
    static var types: [NSPasteboard.PasteboardType] { return [.fileURL, FTPDragPayload.type, CommDrag.type, ElvisDrag.type] }

    // NSDraggingInfo members are methods in the 10.13 SDK (Swift 4.1) and properties from Swift 4.2.
    static func pasteboard(_ info: NSDraggingInfo) -> NSPasteboard {
        #if swift(>=4.2)
        return info.draggingPasteboard
        #else
        return info.draggingPasteboard()
        #endif
    }

    static func sourceMask(_ info: NSDraggingInfo) -> NSDragOperation {
        #if swift(>=4.2)
        return info.draggingSourceOperationMask
        #else
        return info.draggingSourceOperationMask()
        #endif
    }

    static func location(_ info: NSDraggingInfo) -> NSPoint {
        #if swift(>=4.2)
        return info.draggingLocation
        #else
        return info.draggingLocation()
        #endif
    }

    /// alpha.96 (user: a drag of many files was slow to get going): the paths of one drag are read from its
    /// pasteboard once, not again at every mouse move over a pane (thousands of URLs each time).
    private static var pathsCache: (stamp: Int, extra: Int, paths: [String])?

    /// alpha.105: the dragged items with whether each is a folder, from the items themselves - Finder and
    /// PhotoLab end folder URLs with "/" (as Comm, alpha.84), so nothing is read; nil = not known (paths
    /// only in a big drag's names list).
    static func items(_ info: NSDraggingInfo) -> [(path: String, isDir: Bool?)] {
        let objs = pasteboard(info).readObjects(forClasses: [NSURL.self],
                                                options: [NSPasteboard.ReadingOptionKey.urlReadingFileURLsOnly: true]) ?? []
        var out: [(path: String, isDir: Bool?)] = []
        var seen = Set<String>()
        for o in objs {
            guard let u = o as? URL, u.isFileURL else { continue }
            let p = u.path
            // alpha.107: a trailing "/" proves a folder; its absence proves nothing (some drags leave it off).
            if seen.insert(p).inserted { out.append((p, u.hasDirectoryPath ? true : nil)) }
        }
        for p in paths(info) where seen.insert(p).inserted { out.append((p, nil)) }
        return out
    }

    /// The file paths being dragged (file URLs only).
    static func paths(_ info: NSDraggingInfo) -> [String] {
        let stamp = pasteboard(info).changeCount
        let extraStamp = setDragExtra?.stamp ?? -1
        if let c = pathsCache, c.stamp == stamp, c.extra == extraStamp { return c.paths }
        let out = readPaths(info)
        pathsCache = (stamp, extraStamp, out)
        return out
    }

    private static func readPaths(_ info: NSDraggingInfo) -> [String] {
        let objs = pasteboard(info).readObjects(forClasses: [NSURL.self],
                                                options: [NSPasteboard.ReadingOptionKey.urlReadingFileURLsOnly: true]) ?? []
        var out: [String] = []
        for o in objs {
            if let u = o as? URL, u.isFileURL { out.append(u.path) } else if let u = o as? NSURL, let p = u.path { out.append(p) }
        }
        // alpha.103: a big drag's file-names list (it holds every file; the URLs only the first)
        let list = namesList(pasteboard(info))
        if list.count > out.count { out = list }
        // PhotoLab sets: the other files of dragged set rows (this drag only).
        if let x = setDragExtra, x.stamp == pasteboard(info).changeCount {
            for p in x.paths where !out.contains(p) { out.append(p) }
        }
        return out
    }

    /// PhotoLab: the members of set rows in the current list drag (pasteboard change count, paths).
    static var setDragExtra: (stamp: Int, paths: [String])?

    /// FTP items being dragged (set while hovering; used when they are dropped).
    static var ftpDropPayload: FTPDragPayload?
    /// alpha.141: Elvis assets being dragged (their PhotoLab paths), seen by `operation`, used by the drop.
    static var elvisDropPayload: [String]?

    /// The files of a drag started in Photography mode (their XMP sidecars go along when dropped).
    static var photoDrag: Set<String>?
    /// alpha.28: the names in the dragged pictures' folders, from the pane's listing in memory - the
    /// RAW+JPEG twins and XMP sidecars that go along are found in it, without reading the folder again
    /// (that took several seconds on a share, the same for 4 files or 30).
    static var photoDragFolders: [String: [String]] = [:]

    /// The names in a folder: from the drag's listing if it has the folder, else read.
    static func namesIn(_ folder: String) -> [String] {
        if let n = photoDragFolders[folder] { return n }
        return (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }
    /// NSPasteboard.general.changeCount right after a copy in Photography mode (-1: none).
    static var photoClipboardStamp = -1

    // Drive of each folder/item, remembered for one drag (hovering asks many times; network shares are slow).
    private static var cacheStamp = -1
    private static var devices: [String: UInt64] = [:]

    private static func device(_ path: String, follow: Bool) -> UInt64? {
        if let d = devices[path] { return d }
        var e: Int32 = 0
        guard let info = follow ? Sys.statInfo(path, &e) : Sys.lstatInfo(path, &e) else { return nil }
        devices[path] = info.device
        return info.device
    }

    /// What dropping `sources` into `dest` would do: .move, .copy, or [] (refused).
    private static var intoCache: (stamp: Int, count: Int, answers: [String: Bool])?

    static func operation(_ info: NSDraggingInfo, sources: [String], dest: String) -> NSDragOperation {
        let stamp = pasteboard(info).changeCount
        if stamp != cacheStamp {
            cacheStamp = stamp
            devices.removeAll()
        }
        // alpha.141: Elvis. Elvis assets onto a folder = download (asked first); onto a collection = add to it.
        // Files onto an Elvis folder = upload (asked first). Nothing else lands in Elvis.
        if sources.isEmpty, let el = ElvisDrag.read(pasteboard(info)) {
            elvisDropPayload = el
            ftpDropPayload = nil
            if ElvisCatalog.isElvis(dest) { return ElvisDrag.isCollection(dest) ? .copy : [] }
            if VirtualPlaces.isVirtual(dest) { return [] }
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: dest, isDirectory: &isDir) && isDir.boolValue ? .copy : []
        }
        elvisDropPayload = nil
        if ElvisCatalog.isElvis(dest) {
            guard !sources.isEmpty, !sources.contains(where: { VirtualPlaces.isVirtual($0) }) else { return [] }
            // alpha.154 (user): files onto a collection go up into its folder and are added to it
            if ElvisDrag.isCollection(dest) { return ElvisDrag.canUploadInto(Paths.parent(dest)) ? .copy : [] }
            return ElvisDrag.canUploadInto(dest) ? .copy : []
        }
        if sources.isEmpty {
            // 0.16: files dragged out of an FTP pane: downloaded into a local folder (copy only).
            ftpDropPayload = FTPDragPayload.read(pasteboard(info))
            if ftpDropPayload != nil {
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: dest, isDirectory: &isDir) && isDir.boolValue ? .copy : []
            }
            return []
        }
        ftpDropPayload = nil
        // alpha.96: worked out once per drag and folder (not for every file at every mouse move)
        if let c = intoCache, c.stamp == stamp, c.count == sources.count, let r = c.answers[dest] {
            if !r { return [] }
        } else {
            var ok = true
            for s in sources where s == dest || Paths.isInside(dest, root: s) { ok = false; break }   // onto itself or its own subfolder
            if ok && sources.allSatisfyCompat({ Paths.parent($0) == dest }) { ok = false }            // already in that folder
            if intoCache == nil || intoCache!.stamp != stamp || intoCache!.count != sources.count { intoCache = (stamp, sources.count, [:]) }
            intoCache!.answers[dest] = ok
            if !ok { return [] }
        }
        let mask = sourceMask(info)
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let canMove = mask.contains(.move) || mask.contains(.generic)
        if flags.contains(.option) { return mask.contains(.copy) ? .copy : [] }
        if flags.contains(.command) && canMove { return .move }
        if mask == .generic { return .move }
        let same: Bool
        let reg = VolumeRegistry.shared
        if reg.treatAsNetwork(dest) || reg.treatAsNetwork(sources[0]) {
            // Network share at either end: compare the shares by name - no request to a server while hovering.
            same = VolumeRegistry.volumeRoot(dest) == VolumeRegistry.volumeRoot(sources[0])
        } else {
            guard let dd = device(dest, follow: true) else { return [] }
            same = device(sources[0], follow: false).map { $0 == dd } ?? false
        }
        if same && canMove { return .move }
        if mask.contains(.copy) { return .copy }
        if canMove { return .move }
        return []
    }

    /// A list or grid entry that can receive a drop (a folder or volume, not an app or other package).
    static func isDropFolder(_ e: FileEntry) -> Bool {
        if !e.isFolderLike { return false }
        if e.ext == "app" || KindCache.shared.isPackage(e) { return false }
        return true
    }
}

extension BrowserPane {
    /// The folder a drop on the empty part of this pane goes into (nil in search results).
    var dropFolder: String? {
        if currentPath.isEmpty { return nil }
        // alpha.143 (user): a Subfolders view takes drops into the folder it shows (search results don't)
        if list.resultsMode { return recursiveRoot == currentPath ? currentPath : nil }
        return currentPath
    }

    /// Perform a drop. Runs after the drag has finished (questions about name clashes may follow).
    func dropFiles(_ paths: [String], into dest: String, move: Bool) {
        // alpha.141: Elvis - every one asks first (ElvisTransfer); run after the drag has finished.
        if paths.isEmpty, let el = FileDrag.elvisDropPayload {
            FileDrag.elvisDropPayload = nil
            App.log.info("DROP \(el.count) Elvis asset(s) on \(ElvisCatalog.isElvis(dest) ? "a collection" : "a folder")")
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                if ElvisCatalog.isElvis(dest) { ElvisTransfer.addToCollection(el, collection: dest, from: s) } else { ElvisTransfer.download(el, into: dest, from: s) }
            }
            return
        }
        if ElvisCatalog.isElvis(dest) {
            App.log.info("DROP \(paths.count) item(s) on Elvis: upload")
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                ElvisTransfer.upload(paths, into: dest, from: s)
            }
            return
        }
        if paths.isEmpty, let ftp = FileDrag.ftpDropPayload {
            FileDrag.ftpDropPayload = nil
            App.log.info("DROP \(ftp.items.count) FTP item(s) into \(dest): download")
            downloadFTP(ftp, into: dest)
            return
        }
        let sources = paths
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            App.log.info("DROP \(move ? "move" : "copy") \(sources.count) item(s) into \(dest)")
            let folders = Array(Set(sources.map { Paths.parent($0) } + [dest]))
            let fromPhotoMode = FileDrag.photoDrag.map { $0 == Set(sources) } ?? false
            if !fromPhotoMode { FileDrag.photoDragFolders = [:] }
            defer { FileDrag.photoDragFolders = [:] }
            s.transfer(sources, into: dest, move: move, withSidecars: fromPhotoMode) { _ in
                NotificationCenter.default.post(name: .findFoldersChanged, object: s, userInfo: ["folders": folders, "into": dest])
            }
        }
    }
}
