// facespike - PhotoLab P22 spike: InsightFace buffalo_l detection + recognition in Swift through
// onnxruntime's C API, the same steps as tools/facespike/reference.py --pipeline plain (which
// matches the lab's face tool to 0.9999). Prints the same JSON, so compare.py can check them.
//
//   facespike --models DIR --image PICTURE [--max 1600] [--threads N]
//
// DIR holds det_10g.onnx and w600k_r50.onnx (the face tool's buffalo_l folder works as it is).

import Foundation
import CoreGraphics
import ImageIO

func die(_ s: String) -> Never {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    exit(2)
}

var args = CommandLine.arguments.dropFirst()
var models = "", imagePath = "", maxSide = 1600, threads = 0
while let a = args.popFirst() {
    switch a {
    case "--models": models = args.popFirst() ?? ""
    case "--image": imagePath = args.popFirst() ?? ""
    case "--max": maxSide = Int(args.popFirst() ?? "") ?? 1600
    case "--threads": threads = Int(args.popFirst() ?? "") ?? 0
    case "--version":
        print(pl_ort_version().map { String(cString: $0) } ?? "onnxruntime without API version 8")
        exit(0)
    default: die("unknown argument \(a)")
    }
}
if models.isEmpty || imagePath.isEmpty { die("usage: facespike --models DIR --image PICTURE [--max 1600]") }

// MARK: onnxruntime

final class Model {
    let s: UnsafeMutableRawPointer
    init(_ path: String) {
        var err = [CChar](repeating: 0, count: 512)
        guard let s = pl_ort_open(path, Int32(threads), &err, 512) else { die("can't open \(path): \(String(cString: err))") }
        self.s = s
    }
    func run(_ input: [Float], _ shape: [Int64]) -> [[Float]] {
        let n = Int(pl_ort_output_count(s))
        var outs = [UnsafeMutablePointer<Float>?](repeating: nil, count: n)
        var sizes = [Int64](repeating: 0, count: n)
        var err = [CChar](repeating: 0, count: 512)
        let rc = input.withUnsafeBufferPointer { ip in
            shape.withUnsafeBufferPointer { sp in
                pl_ort_run(s, ip.baseAddress, sp.baseAddress, Int32(shape.count), &outs, &sizes, Int32(n), &err, 512)
            }
        }
        if rc != 0 { die("run failed: \(String(cString: err))") }
        var r: [[Float]] = []
        for i in 0..<n {
            r.append(Array(UnsafeBufferPointer(start: outs[i], count: Int(sizes[i]))))
            pl_ort_free(outs[i])
        }
        return r
    }
}

// MARK: The picture: RGB bytes, longest side at most maxSide

struct RGB {
    let w: Int, h: Int
    var p: [UInt8]       // w * h * 3
    @inline(__always) func at(_ x: Int, _ y: Int, _ c: Int) -> Float { return Float(p[(y * w + x) * 3 + c]) }
}

func load(_ path: String) -> RGB {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
        var img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { die("can't read \(path)") }
    if max(img.width, img.height) > maxSide {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxSide,
                                     kCGImageSourceCreateThumbnailWithTransform: false]
        if let t = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) { img = t }
    }
    let w = img.width, h = img.height
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    // The picture's own colour space when it is RGB: no colour conversion (as PIL / OpenCV).
    let cs = (img.colorSpace?.model == .rgb ? img.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
    let drawn: Bool = rgba.withUnsafeMutableBytes { buf in
        guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    if !drawn { die("no bitmap") }
    var rgb = [UInt8](repeating: 0, count: w * h * 3)
    for i in 0..<(w * h) { rgb[i * 3] = rgba[i * 4]; rgb[i * 3 + 1] = rgba[i * 4 + 1]; rgb[i * 3 + 2] = rgba[i * 4 + 2] }
    return RGB(w: w, h: h, p: rgb)
}

// MARK: The steps (as reference.py, plain)

/// Bilinear resize, half-pixel centres (OpenCV INTER_LINEAR), into float RGB.
func resize(_ im: RGB, _ nw: Int, _ nh: Int) -> [Float] {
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

struct Face { var box: [Float]; var score: Float; var kps: [[Float]]; var vector: [Float] = [] }

func detect(_ det: Model, _ im: RGB, size: Int = 640, thresh: Float = 0.5, nms: Float = 0.4) -> [Face] {
    let ratio = Double(im.h) / Double(im.w)
    var nw: Int, nh: Int
    if ratio > 1 { nh = size; nw = Int(Double(size) / ratio) } else { nw = size; nh = Int(Double(size) * ratio) }
    let scale = Float(nh) / Float(im.h)
    let rs = resize(im, nw, nh)
    var blob = [Float](repeating: (0 - 127.5) / 128.0, count: 3 * size * size)
    for y in 0..<nh {
        for x in 0..<nw {
            for c in 0..<3 { blob[c * size * size + y * size + x] = (rs[(y * nw + x) * 3 + c] - 127.5) / 128.0 }
        }
    }
    let outs = det.run(blob, [1, 3, Int64(size), Int64(size)])
    guard outs.count >= 9 else { die("detection model gave \(outs.count) outputs, 9 expected") }
    var faces: [Face] = []
    for (i, s) in [8, 16, 32].enumerated() {
        let sc = outs[i], bb = outs[i + 3], kp = outs[i + 6]
        let g = size / s
        for a in 0..<(g * g * 2) where sc[a] >= thresh {
            let cell = a / 2
            let cx = Float((cell % g) * s), cy = Float((cell / g) * s)
            let b = [cx - bb[a * 4] * Float(s), cy - bb[a * 4 + 1] * Float(s), cx + bb[a * 4 + 2] * Float(s), cy + bb[a * 4 + 3] * Float(s)]
            var k: [[Float]] = []
            for j in 0..<5 { k.append([(cx + kp[a * 10 + j * 2] * Float(s)) / scale, (cy + kp[a * 10 + j * 2 + 1] * Float(s)) / scale]) }
            faces.append(Face(box: b.map { $0 / scale }, score: sc[a], kps: k))
        }
    }
    faces.sort { $0.score > $1.score }
    var keep: [Face] = []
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

let arcface: [(Double, Double)] = [(38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366), (41.5493, 92.3655), (70.7299, 92.2041)]

/// Similarity transform taking the 5 points to ArcFace's (least squares, no reflection), 2x3.
func similarity(_ kps: [[Float]]) -> [Double] {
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
    a /= v; b /= v
    return [a, -b, mdx - (a * msx - b * msy), b, a, mdy - (b * msx + a * msy)]
}

/// 112 x 112 aligned face, bilinear, outside = 0 (cv2.warpAffine).
func warp(_ im: RGB, _ m: [Double], _ size: Int = 112) -> [Float] {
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

func embed(_ rec: Model, _ im: RGB, _ kps: [[Float]]) -> [Float] {
    let crop = warp(im, similarity(kps))
    var blob = [Float](repeating: 0, count: 3 * 112 * 112)
    for i in 0..<(112 * 112) { for c in 0..<3 { blob[c * 112 * 112 + i] = (crop[i * 3 + c] - 127.5) / 127.5 } }
    let v = rec.run(blob, [1, 3, 112, 112])[0]
    let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
    return v.map { $0 / norm }
}

// MARK: Run

let t0 = Date()
let det = Model(models + "/det_10g.onnx")
let rec = Model(models + "/w600k_r50.onnx")
let t1 = Date()
let im = load(imagePath)
var faces = detect(det, im)
let t2 = Date()
for i in faces.indices { faces[i].vector = embed(rec, im, faces[i].kps) }
let t3 = Date()

func r(_ x: Float, _ p: Float = 100) -> Double { return Double((x * p).rounded() / p) }
let json: [String: Any] = [
    "pipeline": "swift",
    "onnxruntime": pl_ort_version().map { String(cString: $0) } ?? "?",
    "size": [im.w, im.h],
    "seconds": ["load models": t1.timeIntervalSince(t0), "detect": t2.timeIntervalSince(t1), "recognise": t3.timeIntervalSince(t2)],
    "faces": faces.map { f -> [String: Any] in
        ["box": f.box.map { r($0) }, "score": r(f.score, 10000), "kps": f.kps.map { $0.map { r($0) } },
         "vector": f.vector.map { r($0, 1_000_000) }]
    },
]
let data = try! JSONSerialization.data(withJSONObject: json, options: [])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write("\n".data(using: .utf8)!)
