// ComboPlaces.swift  (PhotoLab P13, alpha.80: the combo window)
// The combo window's own favourites (separate from the sidebar's, user 2026-12-01) and the rules its
// left panel needs: adding/removing, whether a favourite's drive is mounted (greyed out when not -
// decided from the list of mounted volumes in memory, so an unmounted share is never asked), the
// column sizes it starts with, and which folders the tree leaves out (packages).
// Pure Foundation (tested in --phototest, T-PHOTO-95). Read-only.

import Foundation

enum ComboPlaces {
    /// Default widths of the three columns: tree, contact sheet, inspector (user: 15 / 70 / 15 %).
    static let defaultFractions: [Double] = [0.15, 0.70, 0.15]
    /// Favourites take this part of the left column's height, the tree the rest (user: a quarter).
    static let favoritesFraction = 0.25

    static func normalized(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// `list` with `paths` added at the end (each once; order kept).
    static func added(_ list: [String], _ paths: [String]) -> [String] {
        var out = list
        for p in paths.map(normalized) where !p.isEmpty && !out.contains(p) { out.append(p) }
        return out
    }

    static func removed(_ list: [String], _ path: String) -> [String] {
        let p = normalized(path)
        return list.filter { $0 != p }
    }

    /// Is the drive `path` lives on mounted? Paths under /Volumes need their volume in `mounts`
    /// (mount points, e.g. "/Volumes/Share"); any other path is on the startup disk.
    static func onMountedVolume(_ path: String, mounts: [String]) -> Bool {
        let p = normalized(path)
        guard p.hasPrefix("/Volumes/") else { return true }
        let parts = p.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return false }
        let mountPoint = "/Volumes/" + parts[1]
        return mounts.map(normalized).contains(mountPoint)
    }

    /// Folders that are documents or apps, not places (left out of the tree).
    static let packageExtensions: Set<String> = ["app", "photolabplugin", "bundle", "framework", "plugin", "kext",
                                                 "lrdata", "lrlibrary", "photoslibrary", "fcpbundle", "rtfd", "pkg",
                                                 "xcodeproj", "xcworkspace", "playground", "band", "logicx", "imovielibrary",
                                                 "cosessiondb", "cocatalog", "cocatalogdb"]

    static func isPackage(_ name: String) -> Bool {
        return packageExtensions.contains(Paths.fileExtension(name).lowercased())
    }
}
