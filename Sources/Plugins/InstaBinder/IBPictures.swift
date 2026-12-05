// IBPictures.swift - InstaBinder: the pictures the pages show, from PhotoLab's thumbnail / preview cache
// (host.picture: PhotoLab's readers, never a second read of a share where PhotoLab has it). In memory only.

import AppKit

final class IBPictures {
    static let shared = IBPictures()

    /// Called on the main thread when a picture (or the news that it is missing) arrived.
    var onLoaded: ((String) -> Void)?

    private var small: [String: NSImage] = [:]          // 1024 px: the grid
    private var large: [String: NSImage] = [:]          // 2048 px: the preview (a few kept)
    private var largeOrder: [String] = []
    private var pending = Set<String>()
    private(set) var aspects: [String: CGFloat] = [:]
    private(set) var missing = Set<String>()
    /// Size and date of each picture when it was shown (Cmd-R compares).
    private(set) var stamps: [String: String] = [:]

    /// "size|date" of a file, or nil when it is not there (off the main thread: may be on a share).
    static func stamp(_ path: String) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size = (a[.size] as? NSNumber)?.int64Value ?? -1
        let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)|\(Int(date * 1000))"
    }
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        q.name = "instabinder.pictures"
        return q
    }()

    /// Known width / height of a picture as it stands (main thread).
    func aspect(_ path: String) -> CGFloat? { return IBPlaceholder.from(path)?.aspect ?? aspects[path] }

    func learn(_ a: [String: CGFloat]) { for (k, v) in a where aspects[k] == nil { aspects[k] = v } }

    func isMissing(_ path: String) -> Bool { return missing.contains(path) }

    /// The picture for the grid (or, `large`, the preview); nil until it arrives (then onLoaded).
    func image(_ path: String, large wantLarge: Bool = false) -> NSImage? {
        if IBPlaceholder.isPlaceholder(path) { return nil }      // drawn by InstaBinder, nothing to read
        if wantLarge {
            if let i = large[path] { return i }
            request(path, px: 2048)
            return small[path]
        }
        if let i = small[path] { return i }
        request(path, px: 1024)
        return nil
    }

    private func request(_ path: String, px: Int) {
        let key = "\(px)|\(path)"
        if pending.contains(key) || missing.contains(path) { return }
        pending.insert(key)
        queue.addOperation { [weak self] in
            var img: NSImage? = nil
            if px > 1024 {
                // the Space preview: PhotoLab's cheapest good preview (its saved one, or a read only where cheap)
                if let r = PluginKit.shared.callAndWait("host.picture", ["path": path, "maxPixels": px, "preview": true], timeout: 120).result,
                    let b = r["jpeg"] as? String, let d = Data(base64Encoded: b) { img = NSImage(data: d) }
            } else {
                img = PluginKit.shared.picture(path, maxPixels: px)
            }
            let st = IBPictures.stamp(path)
            let gone = img == nil && st == nil
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.pending.remove(key)
                if let st = st { s.stamps[path] = st }
                if let i = img {
                    var w = i.size.width, h = i.size.height
                    if let r = i.representations.first, r.pixelsWide > 0, r.pixelsHigh > 0 { w = CGFloat(r.pixelsWide); h = CGFloat(r.pixelsHigh) }
                    if w > 0 && h > 0 { s.aspects[path] = w / h }
                    if px > 1024 {
                        // a smaller picture than the grid's (no better preview to be had cheaply): keep the grid's
                        if let sm = s.small[path], let a = sm.representations.first, a.pixelsWide > w.ibInt { s.large[path] = sm } else { s.large[path] = i }
                        s.largeOrder.removeAll { $0 == path }
                        s.largeOrder.append(path)
                        while s.largeOrder.count > 24 { s.large.removeValue(forKey: s.largeOrder.removeFirst()) }
                    } else {
                        s.small[path] = i
                    }
                    s.missing.remove(path)
                } else if gone {
                    s.missing.insert(path)
                } else if px <= 1024 {
                    // Not missing, but PhotoLab gave no picture: a grey stand-in, so it is not asked again and again.
                    let stand = NSImage(size: NSSize(width: 3, height: 2))
                    s.small[path] = stand
                }
                s.onLoaded?(path)
            }
        }
    }

    /// Forgets pictures so they are read again (changed files; Cmd-R).
    func forget(_ paths: [String]) {
        for p in paths { small.removeValue(forKey: p); large.removeValue(forKey: p); missing.remove(p); stamps.removeValue(forKey: p); aspects.removeValue(forKey: p) }
        largeOrder.removeAll { paths.contains($0) }
    }
}

extension CGFloat {
    var ibInt: Int { return Int(self) }
}
