// PreviewFaces.swift  (PhotoLab P22, PLAN.md section 8)
// Faces and names on the preview: F in the preview (or Faces > Faces on the Preview) marks the faces
// of the picture shown, with their names (the face tool's rules) - unknown ones in grey.
// No extra disk or network reads: the picture the preview already holds is what is analysed, once
// per file (remembered by path + size + date for the last 400 pictures, so going back costs nothing).
// Off the main thread; the newest picture wins (arrowing through a shoot never queues up analyses).

import AppKit

/// One face as the preview draws it.
struct PreviewFace {
    let box: [CGFloat]          // x1, y1, x2, y2 as shares (0-1) of the picture
    let name: String?
    let distance: Float
}

final class PreviewFaces {
    static let shared = PreviewFaces()
    private let queue = DispatchQueue(label: "photolab.faces.preview", qos: .userInitiated)
    private let latest = AtomicInt()
    private var memo: [String: [PreviewFace]] = [:]
    private var order: [String] = []
    private let lock = NSLock()

    static var on: Bool {
        get { return UserDefaults.standard.bool(forKey: "preview.faces") }
        set { UserDefaults.standard.set(newValue, forKey: "preview.faces") }
    }

    func known(_ key: String) -> [PreviewFace]? {
        lock.lock(); defer { lock.unlock() }
        return memo[key]
    }

    private func remember(_ key: String, _ f: [PreviewFace]) {
        lock.lock()
        if memo[key] == nil { order.append(key) }
        memo[key] = f
        while order.count > 400 { memo.removeValue(forKey: order.removeFirst()) }
        lock.unlock()
    }

    /// Names change (a face named, the database switched): remembered results are worked out again.
    func forgetAll() {
        lock.lock()
        memo.removeAll()
        order.removeAll()
        lock.unlock()
    }

    /// The faces of a picture the preview shows (cg: the version on screen). done on the main thread,
    /// only if this is still the newest request.
    func analyse(_ cg: CGImage, key: String, done: @escaping ([PreviewFace]) -> Void) {
        if let k = known(key) { done(k); return }
        latest.value += 1
        let token = latest.value
        let flag = latest
        queue.async {
            guard flag.value == token else { return }
            guard let px = FacePixels.from(cg, maxSide: 1600),
                  let found = FaceEngine.shared.faces(in: px, models: Faces.shared.modelsDir) else { return }
            let db = Faces.shared.db
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let faces = found.map { f -> PreviewFace in
                let m = Faces.shared.identify(f, db)
                return PreviewFace(box: f.box.map { CGFloat($0) }.enumerated().map { $0.offset % 2 == 0 ? $0.element / w : $0.element / h },
                                   name: m.isMatch ? m.person?.name : nil, distance: m.distance)
            }
            self.remember(key, faces)
            DispatchQueue.main.async { if flag.value == token { done(faces) } }
        }
    }
}

/// Drawn over the preview's picture; clicks go through to the picture (pan, zoom).
final class FaceOverlayView: NSView {
    var faces: [PreviewFace] = [] { didSet { needsDisplay = true } }
    var picture: () -> CGRect = { .zero }
    override var isFlipped: Bool { return true }
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    override func draw(_ dirtyRect: NSRect) {
        let r = picture()
        guard r.width > 0, !faces.isEmpty else { return }
        let sh = NSShadow()
        sh.shadowColor = NSColor.black
        sh.shadowBlurRadius = 3
        sh.shadowOffset = .zero
        for f in faces where f.box.count == 4 {
            let b = NSRect(x: r.minX + f.box[0] * r.width, y: r.minY + f.box[1] * r.height,
                           width: (f.box[2] - f.box[0]) * r.width, height: (f.box[3] - f.box[1]) * r.height)
            let known = f.name != nil
            (known ? NSColor.white : NSColor(calibratedWhite: 0.75, alpha: 0.8)).setStroke()
            let p = NSBezierPath(rect: b)
            p.lineWidth = known ? 2 : 1
            if !known { p.setLineDash([4, 3], count: 2, phase: 0) }
            p.stroke()
            let text = f.name ?? "?"
            let font = NSFont.boldSystemFont(ofSize: max(10, min(18, b.width / 6)))
            let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: known ? NSColor.white : NSColor(calibratedWhite: 0.85, alpha: 1), .shadow: sh])
            let sz = a.size()
            a.draw(at: NSPoint(x: b.midX - sz.width / 2, y: b.maxY + 2))
        }
    }
}
