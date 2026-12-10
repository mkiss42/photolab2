// PictureGroupsPane.swift
// alpha.131 (user and Justin): which files a pane's commands act on. A view that combines RAW + JPEG +
// sidecar (List: Settings "one row per picture", Contact Sheet: "one tile per picture") acts on whole
// groups (PictureGroups); a view that separates acts on exactly the files picked. The view a command comes
// from decides (a drag, a copy on the clipboard: where it started).

import AppKit

extension BrowserPane {
    /// Does this pane's view combine a RAW, its JPG / HEIC and its sidecar into one picture?
    var combinesGroups: Bool {
        if isFTP || ElvisCatalog.isElvis(currentPath) { return false }     // alpha.149 (user): Elvis separates
        return viewMode == "photo" ? Prefs.hideJPEGTwins : FileSets.enabled
    }

    /// The names in each folder from the listing in memory (main thread; reads nothing).
    func namesInMemory() -> [String: [String]] {
        var byFolder: [String: [String]] = [:]
        for e in list.rootEntries where e.kind == .file { byFolder[Paths.parent(e.path), default: []].append(e.name) }
        return byFolder
    }

    /// The files a file operation acts on. Off the main thread: lists the folders again, so a JPEG another
    /// Mac put there a moment ago goes along too.
    static func operationPaths(_ paths: [String], combined: Bool) -> [String] {
        let all = PictureGroups.forOperation(paths, combined: combined) { d in
            (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []
        }
        if all.count > paths.count { App.log.info("GROUPS \(all.count - paths.count) file(s) go along with their pictures") }
        return all
    }

    /// The pictures (not sidecars - a RAW's sidecar is written with it) a metadata change goes to, from the
    /// listing in memory: the whole groups when the view combines.
    func picturesOfGroups(_ paths: [String]) -> [String] {
        guard combinesGroups else { return paths }
        let byFolder = namesInMemory()
        var out = paths
        var seen = Set(paths)
        for p in PictureGroups.expand(paths, list: { byFolder[$0] ?? [] }) where !seen.contains(p) {
            let n = Paths.lastComponent(p)
            if PhotoFormats.isSidecar(n) || !PhotoFormats.isImage(n) { continue }
            seen.insert(p)
            out.append(p)
        }
        return out
    }
}
