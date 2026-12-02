// ThumbTrack.swift  (PhotoLab P3, alpha.77)
// Which way a file's thumbnail is made, and in what order a folder's background pass goes.
//  - Fast lane (the pane's own workers): pictures and PDFs, read by PhotoLab itself (embedded previews,
//    ImageIO, PDF page 1) - a few small reads each.
//  - Slow lane (one at a time for the whole app, below the pictures on screen): Quick Look, for files
//    PhotoLab can't read itself (movies, AI/EPS, InDesign...) and as a second chance for a picture its own
//    readers gave nothing for. Quick Look may read much more of a file, so it never holds up the pictures.
//    Big Photoshop/TIFF files never go to Quick Look (it would read the whole file over the share).
//  - Background pass: the rest of the folder, from the screen onwards, then the pictures before it.
// Pure Foundation (tested in --phototest, T-PHOTO-93). Read-only.

import Foundation

enum ThumbLane: Equatable {
    case fast       // PhotoLab's own readers
    case slow       // Quick Look
    case none       // an icon only
}

enum ThumbTrack {
    /// Files that are not pictures but get a picture thumbnail (PDF by PhotoLab, the others by Quick Look).
    static let otherTypes: Set<String> = ["pdf", "mov", "mp4", "m4v", "avi", "mts", "m2ts", "mxf",
                                          "ai", "eps", "indd", "svg"]

    /// Pictures in the background pass at a time (one lab request each; = LabThumbs' chunk).
    static let batch = 150

    static func hasThumbnail(_ name: String) -> Bool {
        return lane(name) != .none
    }

    /// The lane a file's thumbnail starts in.
    static func lane(_ name: String) -> ThumbLane {
        let e = Paths.fileExtension(name).lowercased()
        if PhotoFormats.isImage(name) || e == "pdf" { return .fast }
        return otherTypes.contains(e) ? .slow : .none
    }

    /// PhotoLab's own readers gave nothing: is Quick Look worth trying? Not for files Quick Look would
    /// have to read whole (Photoshop, big TIFFs: they get a thumbnail once their preview has been seen).
    static func quickLookAfterOwn(name: String, size: Int64) -> Bool {
        return !PreviewCache.worthCaching(name: name, size: size)
    }

    /// Indexes 0..<count from `start` to the end, then those before it (closest to `start` first).
    static func order(count: Int, start: Int) -> [Int] {
        if count <= 0 { return [] }
        let s = max(0, min(count - 1, start))
        return Array(s..<count) + Array((0..<s).reversed())
    }

    /// `items` in parts of at most `size`.
    static func batches<T>(_ items: [T], size: Int) -> [[T]] {
        let n = max(1, size)
        var out: [[T]] = []
        var at = 0
        while at < items.count {
            out.append(Array(items[at..<min(at + n, items.count)]))
            at += n
        }
        return out
    }
}

/// Thumbnails that could not be made, so they are not tried again on every scroll or every visit.
/// Keys carry the file's size and date: a changed file is tried again. Thread-safe; memory only.
final class ThumbFailures {
    private let lock = NSLock()
    private var keys = Set<String>()
    private let limit: Int

    init(limit: Int = 20_000) { self.limit = limit }

    func contains(_ k: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return keys.contains(k)
    }

    func add(_ k: String) {
        lock.lock(); defer { lock.unlock() }
        if keys.count >= limit { keys.removeAll() }
        keys.insert(k)
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return keys.count
    }
}

/// A flag one thread sets and others read.
final class SharedFlag {
    private let lock = NSLock()
    private var v: Bool
    init(_ v: Bool) { self.v = v }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
