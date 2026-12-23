// GoodbyeModel.swift  (PhotoLab P24, PLAN.md section 4)
// The Goodbye Drill's judgement over a whole job (checked by --facetest). It only says which shots
// are obviously bad - the stills director chooses the selects herself.
// alpha.172: "unusual for that person" is off by default. It asks whether a face is rare, not whether it is
// bad: a good smile among closed mouths is rare, and when most frames of a speech are bad, bad is the usual.
// Untrained: GoodbyeRules' fixed rules (closed eyes, looking away, blur, exposure) and "unusual for
// that person": each person in the job (a named person, or the same face found by its vector) is
// compared with their own other frames; a frame whose mouth (open mid-word, lopsided, stretched,
// tongue / grimace when CLIP is there) is far outside their usual is flagged. Needs 8 frames of them.
// Trained: a saved training (a few bad faces, e.g. "Bob") makes faces that look more like those bad
// ones than like the person's own typical frame go. With CLIP numbers when both have them, else
// the mouth / eye / head geometry.

import Foundation

/// What the drill keeps of one face.
struct DrillFace: Codable {
    var geometry: [Float] = []          // FaceGeometry.features (empty without landmarks)
    var clip: [Float]? = nil            // CLIP numbers of the face (with the model)
    var identity: [Float] = []          // the face vector (who it is), not stored in trainings
    var eye: Float = -1
    var yaw: Float? = nil
    var sharpness: Float? = nil
    var widthShare: Float = 1
    var name: String? = nil

    var simple: GoodbyeFace { return GoodbyeFace(eye: eye, yaw: yaw, sharpness: sharpness, widthShare: widthShare, name: name) }
}

struct DrillPicture {
    let path: String
    let members: [String]
    var faces: [DrillFace]
    var meanLuma: Float?
    var burnt: Float?
}

/// A saved training: bad faces to learn from (kept in PhotoLab's Goodbye folder, exported with the data).
struct GoodbyeTraining: Codable, Equatable {
    struct Example: Codable, Equatable {
        var picture: String             // the file's name (for the list)
        var geometry: [Float]
        var clip: [Float]?
        var thumb: String?              // a small JPEG of the face, base64
        var added: Double
    }
    var name: String
    var person: String? = nil           // only this person's faces (nil: everyone)
    var sensitivity: Int = 1            // 0 loose, 1 normal, 2 strict
    var examples: [Example] = []
    var created: Double = Date().timeIntervalSince1970

    static func == (a: GoodbyeTraining, b: GoodbyeTraining) -> Bool {
        return a.name == b.name && a.person == b.person && a.sensitivity == b.sensitivity && a.examples == b.examples
    }
}

enum FaceGeometry {
    static let names = ["mouth open", "mouth width", "mouth tilt", "mouth corners", "jaw", "brows", "eye left", "eye right", "pitch", "yaw", "roll"]
    static let mouthDims = 0...4

    /// Expression geometry from the 68 landmarks, measured in eye distances (so face size does not
    /// count), turned with the eyes' line (so a tilted head does not count as a tilted mouth).
    static func features(_ l: [[Float]], pose: [Float]) -> [Float] {
        guard l.count == 68 else { return [] }
        func c(_ r: Range<Int>) -> (Float, Float) {
            let n = Float(r.count)
            return (r.reduce(0) { $0 + l[$1][0] } / n, r.reduce(0) { $0 + l[$1][1] } / n)
        }
        let le = c(36..<42), re = c(42..<48)
        let dx = re.0 - le.0, dy = re.1 - le.1
        let iod = max(1e-3, (dx * dx + dy * dy).squareRoot())
        let ca = dx / iod, sa = dy / iod
        // Points in the eyes' frame: x along the eye line, y down, in eye distances.
        func p(_ i: Int) -> (Float, Float) {
            let x = l[i][0] - le.0, y = l[i][1] - le.1
            return ((x * ca + y * sa) / iod, (-x * sa + y * ca) / iod)
        }
        func d(_ a: Int, _ b: Int) -> Float { let u = p(a), v = p(b); return ((u.0 - v.0) * (u.0 - v.0) + (u.1 - v.1) * (u.1 - v.1)).squareRoot() }
        let width = d(48, 54)
        let open = (d(61, 67) + d(62, 66) + d(63, 65)) / 3 / max(1e-3, d(60, 64))
        let tilt = p(54).1 - p(48).1
        let corners = (p(51).1 + p(57).1) / 2 - (p(48).1 + p(54).1) / 2      // + = corners up (smile)
        let jaw = d(33, 8)
        let brows = ((p(19).1 + p(24).1) / 2) * -1                              // above the eye line
        let eL = FaceRules.ear(Array(l[36..<42])), eR = FaceRules.ear(Array(l[42..<48]))
        let ps = pose.count == 3 ? pose.map { $0 / 30 } : [0, 0, 0]
        return [open, width, tilt, corners, jaw, brows, eL, eR] + ps
    }
}

enum GoodbyeJudge {
    /// The minimum number of a person's frames before "unusual for that person" can say anything.
    static let minFrames = 8

    static func median(_ a: [Float]) -> Float {
        guard !a.isEmpty else { return 0 }
        let s = a.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var s: Float = 0
        for i in 0..<min(a.count, b.count) { s += a[i] * b[i] }
        return s
    }

    static func unit(_ v: [Float]) -> [Float] {
        let n = dot(v, v).squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }

    /// Who each face is within the job: its name, else a group of faces with alike vectors (< 0.5).
    static func people(_ pics: [DrillPicture]) -> [[(Int, Int)]] {
        var groups: [String: [(Int, Int)]] = [:]
        var centres: [(key: String, v: [Float])] = []
        for (pi, p) in pics.enumerated() {
            for (fi, f) in p.faces.enumerated() {
                var key: String
                if let n = f.name {
                    key = "n:" + n.lowercased()
                } else if f.identity.count == 512 {
                    if let best = centres.filter({ $0.key.hasPrefix("u:") }).max(by: { dot($0.v, f.identity) < dot($1.v, f.identity) }),
                       1 - dot(best.v, f.identity) < 0.5 {
                        key = best.key
                    } else {
                        key = "u:\(centres.count)"
                        centres.append((key, f.identity))
                    }
                } else {
                    key = "x"
                }
                groups[key, default: []].append((pi, fi))
            }
        }
        return Array(groups.values)
    }

    struct Stats {
        var med: [Float]
        var mad: [Float]
        var clipCentre: [Float]?
        var clipMed: Float = 1
        var clipMad: Float = 0
        var count: Int
    }

    static func stats(_ faces: [DrillFace]) -> Stats {
        let dims = faces.first { !$0.geometry.isEmpty }?.geometry.count ?? 0
        var med = [Float](repeating: 0, count: dims), mad = [Float](repeating: 1, count: dims)
        for k in 0..<dims {
            let v = faces.compactMap { $0.geometry.count == dims ? $0.geometry[k] : nil }
            med[k] = median(v)
            // Robust spread; never below a small floor (a perfectly still face would make every twitch huge).
            mad[k] = max(median(v.map { abs($0 - med[k]) }) * 1.4826, [0.02, 0.03, 0.02, 0.02, 0.04, 0.03, 0.02, 0.02, 0.08, 0.08, 0.08][min(k, 10)])
        }
        var st = Stats(med: med, mad: mad, clipCentre: nil, count: faces.count)
        let clips = faces.compactMap { $0.clip }
        if clips.count >= 2 {
            var c = [Float](repeating: 0, count: clips[0].count)
            for v in clips { for i in 0..<min(c.count, v.count) { c[i] += v[i] } }
            let centre = unit(c)
            let sims = clips.map { dot($0, centre) }
            st.clipCentre = centre
            st.clipMed = median(sims)
            st.clipMad = max(median(sims.map { abs($0 - st.clipMed) }) * 1.4826, 0.01)
        }
        return st
    }

    static func z(_ g: [Float], _ s: Stats) -> [Float] {
        guard g.count == s.med.count else { return [] }
        return (0..<g.count).map { (g[$0] - s.med[$0]) / s.mad[$0] }
    }

    /// How unusual a face is for its person: (how far, which way). nil = not enough frames.
    static func unusual(_ f: DrillFace, _ s: Stats) -> (Float, String)? {
        guard s.count >= minFrames else { return nil }
        var best: (Float, String) = (0, "")
        let zz = z(f.geometry, s)
        for k in FaceGeometry.mouthDims where k < zz.count && abs(zz[k]) > best.0 { best = (abs(zz[k]), FaceGeometry.names[k]) }
        if let c = f.clip, let centre = s.clipCentre {
            let away = (s.clipMed - dot(c, centre)) / s.clipMad
            if away > best.0 { best = (away, "look") }
        }
        return best.1.isEmpty ? nil : best
    }

    /// A training's say on one face: > 0 = more like the bad examples than like the person's own usual.
    static func trained(_ f: DrillFace, _ s: Stats, _ t: GoodbyeTraining) -> Float? {
        guard !t.examples.isEmpty else { return nil }
        if let c = f.clip, let centre = s.clipCentre {
            let ex = t.examples.compactMap { $0.clip }
            if !ex.isEmpty {
                let bad = ex.map { dot(c, $0) }.max() ?? 0
                let usual = dot(c, centre)
                return (bad - usual) / 0.02            // in steps of 0.02 similarity
            }
        }
        let zf = z(f.geometry, s)
        guard !zf.isEmpty else { return nil }
        func dist(_ a: [Float], _ b: [Float]) -> Float { return zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot() }
        let ds = t.examples.compactMap { e -> Float? in let ze = z(e.geometry, s); return ze.count == zf.count ? dist(zf, ze) : nil }
        guard let dBad = ds.min() else { return nil }
        let dUsual = dist(zf, [Float](repeating: 0, count: zf.count))
        guard dUsual > 1.5 else { return -1 }        // an ordinary frame for this person
        return (dUsual - dBad) / max(0.5, dUsual) * 4
    }

    /// Why to say goodbye to each picture (only pictures with a reason are in the answer).
    /// unusualLimit: how far outside the person's usual (robust z), 0 = rule off.
    static func decide(_ pics: [DrillPicture], _ s: GoodbyeSettings, unusualLimit: Float, training: GoodbyeTraining?) -> [Int: [String]] {
        var out: [Int: [String]] = [:]
        let wanted = Set(s.names.map { $0.lowercased() })
        func counts(_ f: DrillFace, _ w: Set<String>) -> Bool {
            return f.widthShare >= s.minFace && (w.isEmpty || (f.name.map { w.contains($0.lowercased()) } ?? false))
        }
        // A training for one person ("Bob") judges only Bob's faces.
        let trainedFor = Set((training?.person).map { [$0.lowercased()] } ?? [])
        for (i, p) in pics.enumerated() {
            let r = GoodbyeRules.reasons(p.faces.map { $0.simple }, meanLuma: p.meanLuma, burnt: p.burnt, s)
            if !r.isEmpty { out[i] = r }
        }
        let limitT: Float = [1.5, 0.5, -0.5][max(0, min(2, training?.sensitivity ?? 1))]
        for group in people(pics) {
            let faces = group.map { pics[$0.0].faces[$0.1] }
            let st = stats(faces)
            for (k, at) in group.enumerated() {
                let f = faces[k]
                let who = f.name ?? "someone"
                if counts(f, wanted), unusualLimit > 0, let u = unusual(f, st), u.0 >= unusualLimit {
                    out[at.0, default: []].append(String(format: "unusual for %@: %@ (%.1f)", who, u.1, u.0))
                }
                if let t = training, counts(f, trainedFor), let v = trained(f, st, t), v > limitT {
                    out[at.0, default: []].append(String(format: "like %@'s bad shots: %@ (%.1f)", t.name, who, v))
                }
            }
        }
        return out
    }
}
