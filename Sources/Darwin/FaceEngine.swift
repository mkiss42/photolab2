// FaceEngine.swift  (PhotoLab P22, PLAN.md section 8)
// Finds faces and makes their face vectors with InsightFace buffalo_l through onnxruntime's C API
// (Vendor/ORTGlue): SCRFD det_10g for faces and 5 points, ArcFace w600k_r50 for the 512-number
// vector. The same steps as the lab's face tool (tools/facespike: 0.9995 alike, also on 10.13).
// CPU only. Models are not bundled: the folder is chosen in Faces > Face Models Folder.
// When the folder also has 1k3d68.onnx and genderage.onnx (buffalo_l has them), each face also gets
// the face tool's 68 3D landmarks (eyes open / closed, head pose, the bogus-face check) and its
// gender and age, with if_compact.py's steps (crop 1.5 x the box, 192 / 96 px, raw pixel values).
// Thread-safe: one engine, one call at a time (a lock); call it off the main thread.

import Foundation
import CoreGraphics
import ImageIO
import PLOrt

struct FoundFace {
    var box: [Float]          // x1, y1, x2, y2 in the picture's pixels
    var score: Float          // detection confidence
    var points: [[Float]]     // eyes, nose, mouth corners
    var vector: [Float] = []  // 512, length 1
    // With 1k3d68 / genderage (empty / -1 without):
    var landmarks: [[Float]] = []   // 68 x (x, y, z) in the picture's pixels
    var pose: [Float] = []          // pitch, yaw, roll (degrees)
    var eyeLeft: Float = -1, eyeRight: Float = -1     // eye aspect ratios
    var eyesInside: Bool?           // the face tool's bogus-face check
    var gender = -1                 // 0 female, 1 male (the model's guess)
    var age = -1

    var eyes: FaceRules.Eye? { return eyeLeft < 0 ? nil : FaceRules.eye(min(eyeLeft, eyeRight)) }
}

/// RGB bytes of a picture (longest side limited).
struct FacePixels {
    let w: Int, h: Int
    var p: [UInt8]
    /// How many original pixels one of these is (boxes scaled back with it).
    var factor: Float = 1
    @inline(__always) func at(_ x: Int, _ y: Int, _ c: Int) -> Float { return Float(p[(y * w + x) * 3 + c]) }

    /// From a CGImage, longest side at most maxSide (the face tool works at 1600).
    static func from(_ image: CGImage, maxSide: Int = 1600) -> FacePixels? {
        var w = image.width, h = image.height
        var f: Float = 1
        if max(w, h) > maxSide {
            f = Float(max(w, h)) / Float(maxSide)
            w = Int((Float(w) / f).rounded()); h = Int((Float(h) / f).rounded())
        }
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        // The picture's own colour space when it is RGB: no colour conversion (as the face tool).
        let cs = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
        let ok: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { rgb[i * 3] = rgba[i * 4]; rgb[i * 3 + 1] = rgba[i * 4 + 1]; rgb[i * 3 + 2] = rgba[i * 4 + 2] }
        return FacePixels(w: w, h: h, p: rgb, factor: f)
    }

    static func from(file: String, maxSide: Int = 1600) -> FacePixels? {
        guard let img = picture(file: file, maxSide: maxSide) else { return nil }
        return from(img, maxSide: maxSide)
    }

    /// The picture as the engine sees it: upright, longest side at most maxSide (0 = full size).
    static func picture(file: String, maxSide: Int = 1600) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil) else { return nil }
        var side = maxSide
        if side <= 0 {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let w = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0, h = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
            side = max(w, h, 1)
        }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: side,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

final class FaceEngine {
    static let shared = FaceEngine()
    static let modelName = "w600k_r50"

    private let lock = NSLock()
    private var det: UnsafeMutableRawPointer?
    private var rec: UnsafeMutableRawPointer?
    private var lmk: UnsafeMutableRawPointer?      // 1k3d68 (optional)
    private var ga: UnsafeMutableRawPointer?       // genderage (optional)
    private var loadedFrom = ""
    private(set) var lastError = ""

    /// The runtime's version, or nil when this build has no engine.
    static var runtimeVersion: String? { return pl_ort_version().map { String(cString: $0) } }

    /// AI Models imported new files: load again on the next use.
    func forgetModels() {
        lock.lock(); loadedFrom = ""; lock.unlock()
    }

    /// Load the two models from `dir` (det_10g.onnx, w600k_r50.onnx); kept until another folder.
    func load(_ dir: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return loadLocked(dir)
    }

    private func loadLocked(_ dir: String) -> Bool {
        if dir == loadedFrom && det != nil && rec != nil { return true }
        if let d = det { pl_ort_close(d); det = nil }
        if let r = rec { pl_ort_close(r); rec = nil }
        if let x = lmk { pl_ort_close(x); lmk = nil }
        if let x = ga { pl_ort_close(x); ga = nil }
        loadedFrom = ""
        guard FaceEngine.runtimeVersion != nil else { lastError = "This PhotoLab has no face engine."; return false }
        var err = [CChar](repeating: 0, count: 512)
        let dp = Paths.join(dir, "det_10g.onnx"), rp = Paths.join(dir, "w600k_r50.onnx")
        guard FileManager.default.fileExists(atPath: dp), FileManager.default.fileExists(atPath: rp) else {
            lastError = "The face models folder needs det_10g.onnx and w600k_r50.onnx (InsightFace buffalo_l)."
            return false
        }
        guard let d = pl_ort_open(dp, 0, &err, 512) else { lastError = "Face detection model: " + String(cString: err); return false }
        guard let r = pl_ort_open(rp, 0, &err, 512) else { pl_ort_close(d); lastError = "Face recognition model: " + String(cString: err); return false }
        let lp = Paths.join(dir, "1k3d68.onnx"), gp = Paths.join(dir, "genderage.onnx")
        if FileManager.default.fileExists(atPath: lp) { lmk = pl_ort_open(lp, 0, &err, 512) }
        if FileManager.default.fileExists(atPath: gp) { ga = pl_ort_open(gp, 0, &err, 512) }
        det = d; rec = r; loadedFrom = dir; lastError = ""
        return true
    }

    private func run(_ s: UnsafeMutableRawPointer, _ input: [Float], _ shape: [Int64]) -> [[Float]]? {
        let n = Int(pl_ort_output_count(s))
        var outs = [UnsafeMutablePointer<Float>?](repeating: nil, count: n)
        var sizes = [Int64](repeating: 0, count: n)
        var err = [CChar](repeating: 0, count: 512)
        let rc = input.withUnsafeBufferPointer { ip in
            shape.withUnsafeBufferPointer { sp in
                pl_ort_run(s, ip.baseAddress, sp.baseAddress, Int32(shape.count), &outs, &sizes, Int32(n), &err, 512)
            }
        }
        defer { for o in outs { pl_ort_free(o) } }
        if rc != 0 { lastError = String(cString: err); return nil }
        return (0..<n).map { Array(UnsafeBufferPointer(start: outs[$0], count: Int(sizes[$0]))) }
    }

    /// Faces in the picture, with their vectors. nil: the engine could not run (lastError says why).
    func faces(in im: FacePixels, models dir: String) -> [FoundFace]? {
        lock.lock(); defer { lock.unlock() }
        guard loadLocked(dir), let det = det, let rec = rec else { return nil }
        guard var found = detect(det, im) else { return nil }
        for i in found.indices {
            guard let v = embed(rec, im, found[i].points) else { return nil }
            found[i].vector = v
            attributes(&found[i], im)
        }
        // Back to the picture's own pixels.
        if im.factor != 1 {
            for i in found.indices {
                found[i].box = found[i].box.map { $0 * im.factor }
                found[i].points = found[i].points.map { $0.map { $0 * im.factor } }
                found[i].landmarks = found[i].landmarks.map { $0.map { $0 * im.factor } }
            }
        }
        return found
    }

    // MARK: Steps (as tools/facespike/reference.py --pipeline plain)

    static func resize(_ im: FacePixels, _ nw: Int, _ nh: Int) -> [Float] {
        var out = [Float](repeating: 0, count: nw * nh * 3)
        let sx = Float(im.w) / Float(nw), sy = Float(im.h) / Float(nh)
        for y in 0..<nh {
            let fy0 = min(max((Float(y) + 0.5) * sy - 0.5, 0), Float(im.h - 1))
            let y0 = Int(fy0), y1 = min(y0 + 1, im.h - 1), fy = fy0 - Float(y0)
            for x in 0..<nw {
                let fx0 = min(max((Float(x) + 0.5) * sx - 0.5, 0), Float(im.w - 1))
                let x0 = Int(fx0), x1 = min(x0 + 1, im.w - 1), fx = fx0 - Float(x0)
                for c in 0..<3 {
                    let top = im.at(x0, y0, c) * (1 - fx) + im.at(x1, y0, c) * fx
                    let bot = im.at(x0, y1, c) * (1 - fx) + im.at(x1, y1, c) * fx
                    out[(y * nw + x) * 3 + c] = top * (1 - fy) + bot * fy
                }
            }
        }
        return out
    }

    private func detect(_ det: UnsafeMutableRawPointer, _ im: FacePixels, size: Int = 640, thresh: Float = 0.5, nms: Float = 0.4) -> [FoundFace]? {
        let ratio = Double(im.h) / Double(im.w)
        var nw: Int, nh: Int
        if ratio > 1 { nh = size; nw = Int(Double(size) / ratio) } else { nw = size; nh = Int(Double(size) * ratio) }
        nw = max(1, nw); nh = max(1, nh)
        let scale = Float(nh) / Float(im.h)
        let rs = FaceEngine.resize(im, nw, nh)
        var blob = [Float](repeating: (0 - 127.5) / 128.0, count: 3 * size * size)
        for y in 0..<nh {
            for x in 0..<nw {
                for c in 0..<3 { blob[c * size * size + y * size + x] = (rs[(y * nw + x) * 3 + c] - 127.5) / 128.0 }
            }
        }
        guard let outs = run(det, blob, [1, 3, Int64(size), Int64(size)]) else { return nil }
        guard outs.count >= 9 else { lastError = "the detection model gave \(outs.count) outputs, 9 expected"; return nil }
        var faces: [FoundFace] = []
        for (i, s) in [8, 16, 32].enumerated() {
            let sc = outs[i], bb = outs[i + 3], kp = outs[i + 6]
            let g = size / s
            let n = min(g * g * 2, sc.count)
            for a in 0..<n where sc[a] >= thresh {
                let cell = a / 2
                let cx = Float((cell % g) * s), cy = Float((cell / g) * s), fs = Float(s)
                let b = [cx - bb[a * 4] * fs, cy - bb[a * 4 + 1] * fs, cx + bb[a * 4 + 2] * fs, cy + bb[a * 4 + 3] * fs]
                var k: [[Float]] = []
                for j in 0..<5 { k.append([(cx + kp[a * 10 + j * 2] * fs) / scale, (cy + kp[a * 10 + j * 2 + 1] * fs) / scale]) }
                faces.append(FoundFace(box: b.map { $0 / scale }, score: sc[a], points: k))
            }
        }
        faces.sort { $0.score > $1.score }
        var keep: [FoundFace] = []
        func area(_ b: [Float]) -> Float { return (b[2] - b[0] + 1) * (b[3] - b[1] + 1) }
        for f in faces {
            let over = keep.contains { k in
                let iw = max(0, min(f.box[2], k.box[2]) - max(f.box[0], k.box[0]) + 1)
                let ih = max(0, min(f.box[3], k.box[3]) - max(f.box[1], k.box[1]) + 1)
                let inter = iw * ih
                return inter / (area(f.box) + area(k.box) - inter) > nms
            }
            if !over { keep.append(f) }
        }
        return keep
    }

    /// Whether this folder's extra models are loaded (landmarks: eyes and pose; gender and age).
    var hasLandmarks: Bool { lock.lock(); defer { lock.unlock() }; return lmk != nil }

    /// InsightFace's mean face (68 x 3), bundled as meanshape_68.json (or next to the models).
    static let meanShape: [[Double]]? = {
        var paths: [String] = []
        if let p = Bundle.main.path(forResource: "meanshape_68", ofType: "json") { paths.append(p) }
        paths.append(Paths.join(UserDefaults.standard.string(forKey: "faces.models") ?? "", "meanshape_68.json"))
        for p in paths {
            if let d = FileManager.default.contents(atPath: p), let a = try? JSONSerialization.jsonObject(with: d) as? [[Double]], a.count == 68 { return a }
        }
        return nil
    }()

    /// if_compact.py Landmark.get / Attribute.get: the face's box 1.5 x, centred, scaled to the model's
    /// size (192 landmarks, 96 gender/age), raw 0-255 RGB values.
    private func attributes(_ f: inout FoundFace, _ im: FacePixels) {
        let b = f.box
        let w = b[2] - b[0], h = b[3] - b[1]
        let cx = Double(b[2] + b[0]) / 2, cy = Double(b[3] + b[1]) / 2
        func blob(_ size: Int) -> ([Float], Double, Double, Double) {
            let s = Double(size) / (Double(max(w, h)) * 1.5)
            let tx = Double(size) / 2 - cx * s, ty = Double(size) / 2 - cy * s
            let crop = FaceEngine.warp(im, [s, 0, tx, 0, s, ty], size)
            var out = [Float](repeating: 0, count: 3 * size * size)
            for i in 0..<(size * size) { for c in 0..<3 { out[c * size * size + i] = crop[i * 3 + c] } }
            return (out, s, tx, ty)
        }
        if let m = lmk {
            let (bl, s, tx, ty) = blob(192)
            if let pred = run(m, bl, [1, 3, 192, 192])?.first, pred.count >= 68 * 3 {
                let start = (pred.count / 3 - 68) * 3          // the last 68 points
                var pts: [[Float]] = []
                for k in 0..<68 {
                    let x = (Double(pred[start + k * 3]) + 1) * 96, y = (Double(pred[start + k * 3 + 1]) + 1) * 96
                    let z = Double(pred[start + k * 3 + 2]) * 96
                    pts.append([Float((x - tx) / s), Float((y - ty) / s), Float(z / s)])
                }
                f.landmarks = pts
                if let e = FaceRules.eyes(pts) { f.eyeLeft = e.left; f.eyeRight = e.right }
                f.eyesInside = FaceRules.eyesInside(lmk: pts, kps: f.points)
                if let mean = FaceEngine.meanShape, let p = FaceRules.pose(mean: mean, lmk: pts) { f.pose = p }
            }
        }
        if let g = ga {
            let (bl, _, _, _) = blob(96)
            if let pred = run(g, bl, [1, 3, 96, 96])?.first, pred.count >= 3 {
                f.gender = pred[0] >= pred[1] ? 0 : 1
                f.age = Int((Double(pred[2]) * 100).rounded())
            }
        }
    }

    static let arcface: [(Double, Double)] = [(38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366), (41.5493, 92.3655), (70.7299, 92.2041)]

    /// Similarity transform taking the 5 points to ArcFace's (least squares, no reflection), 2x3.
    static func similarity(_ kps: [[Float]]) -> [Double] {
        let src = kps.map { (Double($0[0]), Double($0[1])) }
        let n = Double(src.count)
        let msx = src.map { $0.0 }.reduce(0, +) / n, msy = src.map { $0.1 }.reduce(0, +) / n
        let mdx = arcface.map { $0.0 }.reduce(0, +) / n, mdy = arcface.map { $0.1 }.reduce(0, +) / n
        var a = 0.0, b = 0.0, v = 0.0
        for (s, d) in zip(src, arcface) {
            let sx = s.0 - msx, sy = s.1 - msy, dx = d.0 - mdx, dy = d.1 - mdy
            a += sx * dx + sy * dy
            b += sx * dy - sy * dx
            v += sx * sx + sy * sy
        }
        if v == 0 { return [1, 0, 0, 0, 1, 0] }
        a /= v; b /= v
        return [a, -b, mdx - (a * msx - b * msy), b, a, mdy - (b * msx + a * msy)]
    }

    /// The aligned face (size x size RGB floats), bilinear, outside = 0 (cv2.warpAffine).
    static func warp(_ im: FacePixels, _ m: [Double], _ size: Int = 112) -> [Float] {
        let det = m[0] * m[4] - m[1] * m[3]
        let i0 = m[4] / det, i1 = -m[1] / det, i3 = -m[3] / det, i4 = m[0] / det
        let i2 = -(i0 * m[2] + i1 * m[5]), i5 = -(i3 * m[2] + i4 * m[5])
        var out = [Float](repeating: 0, count: size * size * 3)
        func px(_ x: Int, _ y: Int, _ c: Int) -> Float { return x >= 0 && x < im.w && y >= 0 && y < im.h ? im.at(x, y, c) : 0 }
        for y in 0..<size {
            for x in 0..<size {
                let sx = i0 * Double(x) + i1 * Double(y) + i2, sy = i3 * Double(x) + i4 * Double(y) + i5
                let x0 = Int(floor(sx)), y0 = Int(floor(sy))
                let fx = Float(sx - Double(x0)), fy = Float(sy - Double(y0))
                for c in 0..<3 {
                    let top = px(x0, y0, c) * (1 - fx) + px(x0 + 1, y0, c) * fx
                    let bot = px(x0, y0 + 1, c) * (1 - fx) + px(x0 + 1, y0 + 1, c) * fx
                    out[(y * size + x) * 3 + c] = top * (1 - fy) + bot * fy
                }
            }
        }
        return out
    }

    private func embed(_ rec: UnsafeMutableRawPointer, _ im: FacePixels, _ kps: [[Float]]) -> [Float]? {
        let crop = FaceEngine.warp(im, FaceEngine.similarity(kps))
        var blob = [Float](repeating: 0, count: 3 * 112 * 112)
        for i in 0..<(112 * 112) { for c in 0..<3 { blob[c * 112 * 112 + i] = (crop[i * 3 + c] - 127.5) / 127.5 } }
        guard let v = run(rec, blob, [1, 3, 112, 112])?.first, !v.isEmpty else { return nil }
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return norm > 0 ? v.map { $0 / norm } : v
    }

    /// The aligned face as a small picture (for the panels), from the same pixels.
    static func faceImage(_ im: FacePixels, points: [[Float]], size: Int = 112) -> CGImage? {
        let pts = points.map { $0.map { $0 / im.factor } }
        let crop = warp(im, similarity(pts), size)
        var rgba = [UInt8](repeating: 255, count: size * size * 4)
        for i in 0..<(size * size) { for c in 0..<3 { rgba[i * 4 + c] = UInt8(max(0, min(255, crop[i * 3 + c].rounded()))) } }
        guard let prov = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
