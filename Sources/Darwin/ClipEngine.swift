// ClipEngine.swift  (PhotoLab P24 / P25, PLAN.md section 8)
// OpenAI's CLIP ViT-B/32 image encoder through onnxruntime (the same C door as the face engine):
// a picture (or a part of one) becomes 512 numbers that describe what it looks like - expression,
// mouth, blur, what is in it. The Goodbye Drill's trainings compare these; semantic search (P25)
// will use them too. The model file is clip-vit-b32-visual.onnx (tools/clip/export_clip.py makes it
// from OpenAI's weights, MIT licence), looked for next to the face models or in PhotoLab's Models
// folder. Preprocessing as CLIPImageProcessor: shortest side to 224, centre 224 x 224, RGB,
// mean / std below. Thread-safe (a lock); call it off the main thread.

import Foundation
import CoreGraphics
import PLOrt

final class ClipEngine {
    static let shared = ClipEngine()
    static let fileName = "clip-vit-b32-visual.onnx"
    /// P25: the text half and its tokenizer's merges (tools/clip/export_clip_text.py), kept beside it.
    static let textFileName = "clip-vit-b32-text.onnx"
    static let mergesFileName = "clip-merges.txt"
    static let mean: [Float] = [0.48145466, 0.4578275, 0.40821073]
    static let std: [Float] = [0.26862954, 0.26130258, 0.27577711]

    private let lock = NSLock()
    private var session: UnsafeMutableRawPointer?
    private var loadedFrom = ""
    private(set) var lastError = ""

    /// Where the model is looked for (the first that exists).
    static func candidates(faceModels: String, name: String = fileName) -> [String] {
        return [Paths.join(faceModels, name), Paths.join(Paths.parent(faceModels), name),
                Paths.join(Paths.join(App.files.supportDir, "Models"), name)]
    }

    /// The text model and its merges, when both are there (the same places as the picture model).
    static func textPaths(faceModels: String) -> (model: String, merges: String)? {
        let fm = FileManager.default
        guard let m = candidates(faceModels: faceModels, name: textFileName).first(where: { fm.fileExists(atPath: $0) }),
            let g = candidates(faceModels: faceModels, name: mergesFileName).first(where: { fm.fileExists(atPath: $0) }) else { return nil }
        return (m, g)
    }

    private var textSession: UnsafeMutableRawPointer?
    private var textFrom = ""
    private var tokenizer: ClipTokenizer?
    private var tokenizerFrom = ""

    /// 512 numbers of length 1 for a text (no prompt added here), or nil (lastError).
    func embedText(_ text: String, model: String, merges: String) -> (vector: [Float], ids: [Int])? {
        lock.lock(); defer { lock.unlock() }
        if tokenizer == nil || tokenizerFrom != merges {
            tokenizer = ClipTokenizer(mergesFile: merges)
            tokenizerFrom = merges
        }
        guard let tok = tokenizer else { lastError = "CLIP: the merges file could not be read"; return nil }
        if textSession == nil || textFrom != model {
            if let s = textSession { pl_ort_close(s); textSession = nil }
            var err = [CChar](repeating: 0, count: 512)
            guard let s = pl_ort_open(model, 0, &err, 512) else { lastError = "CLIP text model: " + String(cString: err); return nil }
            textSession = s
            textFrom = model
        }
        guard let s = textSession else { return nil }
        let ids = tok.ids(text)
        let blob = ids.map { Float($0) }
        var outs = [UnsafeMutablePointer<Float>?](repeating: nil, count: 4)
        var sizes = [Int64](repeating: 0, count: 4)
        var err = [CChar](repeating: 0, count: 512)
        let shape: [Int64] = [1, Int64(ClipTokenizer.contextLength)]
        let rc = blob.withUnsafeBufferPointer { ip in pl_ort_run(s, ip.baseAddress, shape, 2, &outs, &sizes, 4, &err, 512) }
        defer { for o in outs { if let o = o { pl_ort_free(o) } } }
        guard rc == 0 else { lastError = "CLIP text: " + String(cString: err); return nil }
        guard let i = sizes.firstIndex(of: 512), let p = outs[i] else { lastError = "CLIP text: no 512-number output"; return nil }
        let v = Array(UnsafeBufferPointer(start: p, count: 512))
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return (n > 0 ? v.map { $0 / n } : v, ids)
    }

    static func modelPath(faceModels: String) -> String? {
        return candidates(faceModels: faceModels).first { FileManager.default.fileExists(atPath: $0) }
    }

    private func load(_ path: String) -> Bool {
        if session != nil && loadedFrom == path { return true }
        if let s = session { pl_ort_close(s); session = nil }
        var err = [CChar](repeating: 0, count: 512)
        guard let s = pl_ort_open(path, 0, &err, 512) else { lastError = "CLIP model: " + String(cString: err); return false }
        session = s
        loadedFrom = path
        return true
    }

    /// The CLIP picture: shortest side 224, the centre 224 x 224 (CLIPImageProcessor).
    static func input(_ im: CGImage) -> [Float]? {
        let w = im.width, h = im.height
        guard w > 0, h > 0 else { return nil }
        let s = 224.0 / Double(min(w, h))
        let rw = max(224, Int((Double(w) * s).rounded())), rh = max(224, Int((Double(h) * s).rounded()))
        var px = [UInt8](repeating: 0, count: 224 * 224 * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 224, height: 224, bitsPerComponent: 8, bytesPerRow: 224 * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            // Top-left of the centred crop; CoreGraphics draws from the bottom-left.
            let ox = Double(rw - 224) / 2, oy = Double(rh - 224) / 2
            ctx.draw(im, in: CGRect(x: -ox, y: -(Double(rh) - 224 - oy), width: Double(rw), height: Double(rh)))
            return true
        }
        guard ok else { return nil }
        var blob = [Float](repeating: 0, count: 3 * 224 * 224)
        for i in 0..<(224 * 224) {
            for c in 0..<3 { blob[c * 224 * 224 + i] = (Float(px[i * 4 + c]) / 255 - mean[c]) / std[c] }
        }
        return blob
    }

    /// 512 numbers of length 1, or nil (no model, or it failed: lastError).
    func embed(_ im: CGImage, model: String) -> [Float]? {
        guard let blob = ClipEngine.input(im) else { lastError = "the picture could not be prepared"; return nil }
        lock.lock(); defer { lock.unlock() }
        guard load(model), let s = session else { return nil }
        var outs = [UnsafeMutablePointer<Float>?](repeating: nil, count: 4)
        var sizes = [Int64](repeating: 0, count: 4)
        var err = [CChar](repeating: 0, count: 512)
        let shape: [Int64] = [1, 3, 224, 224]
        let rc = blob.withUnsafeBufferPointer { ip in pl_ort_run(s, ip.baseAddress, shape, 4, &outs, &sizes, 4, &err, 512) }
        defer { for o in outs { if let o = o { pl_ort_free(o) } } }
        guard rc == 0 else { lastError = "CLIP: " + String(cString: err); return nil }
        // The output with 512 numbers (image_embeds).
        guard let i = sizes.firstIndex(of: 512), let p = outs[i] else { lastError = "CLIP: no 512-number output"; return nil }
        let v = Array(UnsafeBufferPointer(start: p, count: 512))
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return n > 0 ? v.map { $0 / n } : v
    }
}
