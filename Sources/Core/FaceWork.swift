// FaceWork.swift  (PhotoLab P22, PLAN.md section 8)
// The pieces of the Faces window that are plain logic (checked by --facetest):
// - FaceWorkList: the pictures waiting to be analysed, one worker at a time; a picture can be moved
//   to the front (clicked in the filmstrip, a screen grab), and Stop empties the list at once.
// - FaceGrab.rect: the face tool's FaceGrabber crop around a face box.
// - FacePictures.choose: one picture per RAW+JPEG pair (the JPEG: quicker to read).

import Foundation

struct FaceWorkItem {
    let id: Int
    let path: String
    let screen: Bool      // a screen grab in PhotoLab's temporary folder (removed after reading)
}

final class FaceWorkList {
    private let lock = NSLock()
    private var pending: [FaceWorkItem] = []
    private var running = false

    /// Adds items; true = no worker is running, the caller starts one (which calls next() until nil).
    func add(_ items: [FaceWorkItem], front: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if front { pending.insert(contentsOf: items, at: 0) } else { pending.append(contentsOf: items) }
        if running || pending.isEmpty { return false }
        running = true
        return true
    }

    /// The next item for the worker; nil = nothing left (the worker ends, a later add starts a new one).
    func next() -> FaceWorkItem? {
        lock.lock(); defer { lock.unlock() }
        if pending.isEmpty { running = false; return nil }
        return pending.removeFirst()
    }

    /// Move a waiting item to the front. false = it is not waiting (done, running or stopped).
    @discardableResult
    func bump(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return false }
        let it = pending.remove(at: i)
        pending.insert(it, at: 0)
        return true
    }

    /// Stop: everything still waiting is taken off (returned, so the window can mark it).
    func stop() -> [FaceWorkItem] {
        lock.lock(); defer { lock.unlock() }
        let all = pending
        pending.removeAll()
        return all
    }

    var waiting: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count
    }
}

enum FaceGrab {
    /// The face tool's crop_image_for_facegrab: the box widened by w/2.5 on each side, h/2.5 above and
    /// h/1.8 below (head and shoulders), kept inside the picture. Returns x, y, w, h (top-left origin).
    static func rect(box: [Double], width: Int, height: Int) -> [Double] {
        guard box.count >= 4 else { return [0, 0, 0, 0] }
        let w = box[2] - box[0], h = box[3] - box[1]
        let x1 = max(0, box[0] - w / 2.5), y1 = max(0, box[1] - h / 2.5)
        let x2 = min(Double(width), box[2] + w / 2.5), y2 = min(Double(height), box[3] + h / 1.8)
        return [x1.rounded(), y1.rounded(), max(0, (x2 - x1).rounded()), max(0, (y2 - y1).rounded())]
    }
}

enum FacePictures {
    /// Pictures to analyse from a selection: one per RAW+JPEG pair (the JPEG), in the selection's order.
    static func choose(_ paths: [String], isRaw: (String) -> Bool) -> [String] {
        func key(_ p: String) -> String {
            let n = Paths.lastComponent(p)
            let ext = Paths.fileExtension(n)
            let base = ext.isEmpty ? n : String(n.dropLast(ext.count + 1))
            return (Paths.parent(p) + "/" + base).lowercased()
        }
        var best: [String: String] = [:]
        for p in paths {
            let k = key(p)
            if let have = best[k] { if isRaw(have) && !isRaw(p) { best[k] = p } } else { best[k] = p }
        }
        var seen = Set<String>(), out: [String] = []
        for p in paths {
            let k = key(p)
            if !seen.contains(k), let b = best[k] { seen.insert(k); out.append(b) }
        }
        return out
    }
}
