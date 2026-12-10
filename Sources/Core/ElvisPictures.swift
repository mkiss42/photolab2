// ElvisPictures.swift
// 1.0.0-alpha.134: thumbnails and previews of Elvis items - Elvis's own renditions only (its thumbnail and
// its 1600 px preview, both from Elvis's own storage: they never touch an original, so never a tape).
// At most 8 pictures are fetched at once by this Mac (several Macs browse the same server). Never waits on
// the network on the main thread: there, only what is already in memory. ImageMeta decodes the bytes and
// keeps thumbnails in PhotoLab's thumbnail cache (by path, size and date).

import Foundation

enum ElvisPictures {
    private static let gate = DispatchSemaphore(value: 8)
    private static let memory: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.countLimit = 400
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()
    /// Addresses Elvis would not give a picture for, so they are not asked again and again this session.
    private static let lock = NSLock()
    private static var failed = Set<String>()

    /// Thumbnail-sized pictures up to this many pixels come from the thumbnail; bigger from the preview.
    static let thumbnailLimit = 360

    /// The picture for an Elvis path at about `maxPixels` (thumbnail or preview); nil when there is none.
    /// For a collection, the thumbnails of up to four members (ImageMeta puts them together).
    static func data(_ path: String, maxPixels: Int) -> [Data] {
        guard let r = ElvisCatalog.shared.ref(path) else { return [] }
        switch r.kind {
        case .folder, .more:
            return []
        case .collection:
            return []           // alpha.146: a collection's picture is the collection icon (ImageMeta), nothing to fetch
        case .asset:
            if maxPixels > thumbnailLimit, !r.previewURL.isEmpty, let d = fetch(r.previewURL) { return [d] }
            guard r.hasThumbnail, !r.thumbnailURL.isEmpty, let d = fetch(r.thumbnailURL) else { return [] }
            return [d]
        }
    }

    private static func fetch(_ url: String) -> Data? {
        let key = NSString(string: url)
        if let d = memory.object(forKey: key) { return d as Data }
        if Thread.isMainThread { return nil }
        lock.lock(); let bad = failed.contains(url); lock.unlock()
        if bad { return nil }
        guard let c = ElvisCatalog.shared.client else { return nil }
        gate.wait()
        defer { gate.signal() }
        if let d = memory.object(forKey: key) { return d as Data }
        do {
            let d = try c.picture(url)
            memory.setObject(d as NSData, forKey: key, cost: d.count)
            return d
        } catch let e as ElvisError {
            if e.kind == .server || e.kind == .blocked {
                lock.lock(); failed.insert(url); lock.unlock()
            }
            Log.shared?.warn("W-ELVIS-2 picture not shown: \(e.message)")
            return nil
        } catch {
            return nil
        }
    }

    /// After logging in again as someone else, or a server change.
    static func forget() {
        memory.removeAllObjects()
        lock.lock(); failed.removeAll(); lock.unlock()
    }
}
