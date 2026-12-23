// GoodbyeRules.swift  (PhotoLab P24, PLAN.md section 4)
// The Goodbye Drill's rules: which shots to say goodbye to. Plain logic (checked by --facetest).
// The starting point is the face tool's Tag on Ingest (ft_gui_2.py IngestTagWorker): a picture is
// marked when a face's eyes are at or under 0.25 (its eye aspect ratio from the 68 landmarks),
// for everyone or for a list of names. New, off until the user turns them on (their limits are to be
// measured on the lab's pictures; the values are shown so they can be): looking away, blurry face,
// too dark / too bright.

import Foundation

struct GoodbyeSettings: Codable, Equatable {
    var closedEyes = true
    var eyeLimit: Float = 0.25          // the face tool's Tag on Ingest
    var lookAway = false
    var yawLimit: Float = 30            // degrees left or right
    var blurry = false
    var sharpLimit: Float = 40          // variance of the Laplacian on the 112 px aligned face
    var exposure = false
    var darkLimit: Float = 35           // mean brightness 0-255
    var brightLimit: Float = 0.05       // share of pixels burnt out (>= 250)
    var minFace: Float = 0              // faces narrower than this share of the picture are left out
    var names: [String] = []            // empty: everyone
    var unusual = false                 // unusual for that person (GoodbyeJudge); off since alpha.172: it marks good speaking shots
    var unusualLevel = 1                // 0 loose, 1 normal, 2 strict
    var training: String? = nil         // a saved training's name

    /// How far outside a person's usual (robust z) counts as unusual.
    var unusualLimit: Float { return unusual ? [6, 4.5, 3.5][max(0, min(2, unusualLevel))] : 0 }

    static var saved: GoodbyeSettings {
        get {
            guard let d = UserDefaults.standard.data(forKey: "goodbye.settings"), var s = try? JSONDecoder().decode(GoodbyeSettings.self, from: d) else { return GoodbyeSettings() }
            // alpha.172 (user): "unusual for that person" goes off once, also where it was saved as on; ticked again it stays on.
            if !UserDefaults.standard.bool(forKey: "goodbye.unusualOff") { s.unusual = false }
            return s
        }
        set {
            guard let d = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(d, forKey: "goodbye.settings")
            UserDefaults.standard.set(true, forKey: "goodbye.unusualOff")
        }
    }
}

/// What the drill needs to know of one face.
struct GoodbyeFace {
    var eye: Float = -1                 // the smaller eye aspect ratio; -1 = no landmarks
    var yaw: Float?
    var sharpness: Float?
    var widthShare: Float = 1           // face width / picture width
    var name: String?                   // the face database's name (by its rules)
}

enum GoodbyeRules {
    /// Why to say goodbye to a picture (empty: keep it).
    static func reasons(_ faces: [GoodbyeFace], meanLuma: Float?, burnt: Float?, _ s: GoodbyeSettings) -> [String] {
        var out: [String] = []
        let wanted = Set(s.names.map { $0.lowercased() })
        let considered = faces.filter { f in
            f.widthShare >= s.minFace && (wanted.isEmpty || (f.name.map { wanted.contains($0.lowercased()) } ?? false))
        }
        func who(_ f: GoodbyeFace) -> String { return f.name ?? "someone" }
        if s.closedEyes, let f = considered.first(where: { $0.eye >= 0 && $0.eye <= s.eyeLimit }) {
            out.append(String(format: "eyes closed: %@ (%.3f)", who(f), f.eye))
        }
        if s.lookAway, let f = considered.first(where: { ($0.yaw.map { abs($0) > s.yawLimit }) ?? false }) {
            out.append(String(format: "looking away: %@ (%.0f\u{00B0})", who(f), f.yaw ?? 0))
        }
        if s.blurry, !considered.isEmpty, considered.allSatisfy({ ($0.sharpness ?? .greatestFiniteMagnitude) < s.sharpLimit }) {
            let best = considered.compactMap { $0.sharpness }.max() ?? 0
            out.append(String(format: "no sharp face (best %.0f)", best))
        }
        if s.exposure {
            if let m = meanLuma, m < s.darkLimit { out.append(String(format: "too dark (%.0f)", m)) }
            if let b = burnt, b > s.brightLimit { out.append(String(format: "too bright (%.0f%% burnt out)", b * 100)) }
        }
        return out
    }

    /// Sharpness: variance of the 4-neighbour Laplacian of a grey picture (w x h values 0-255).
    static func sharpness(_ g: [Float], _ w: Int, _ h: Int) -> Float {
        guard w > 2, h > 2, g.count >= w * h else { return 0 }
        var sum: Double = 0, sq: Double = 0
        var n = 0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let l = Double(g[i - 1] + g[i + 1] + g[i - w] + g[i + w] - 4 * g[i])
                sum += l; sq += l * l; n += 1
            }
        }
        let m = sum / Double(n)
        return Float(sq / Double(n) - m * m)
    }

    /// Mean brightness and the share of burnt-out pixels of RGB bytes (every `step`th pixel).
    static func exposure(_ rgb: [UInt8], step: Int = 7) -> (mean: Float, burnt: Float) {
        let n = rgb.count / 3
        guard n > 0 else { return (0, 0) }
        var sum: Double = 0
        var hot = 0, seen = 0
        var i = 0
        while i < n {
            let r = Double(rgb[i * 3]), g = Double(rgb[i * 3 + 1]), b = Double(rgb[i * 3 + 2])
            let y = 0.299 * r + 0.587 * g + 0.114 * b
            sum += y
            if y >= 250 { hot += 1 }
            seen += 1
            i += step
        }
        return (Float(sum / Double(seen)), Float(hot) / Float(seen))
    }
}
