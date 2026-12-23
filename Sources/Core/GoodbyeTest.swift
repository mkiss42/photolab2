// GoodbyeTest.swift  (PhotoLab P24, alpha.172 - PLAN.md Decision Log 2026-12-22 "Goodbye Drill v3")
// The plain logic behind "Test on Finished Jobs" and the Teach marks (checked by --facetest):
//   - ShotNumber: the camera's part of a file name (_DSC1234, DJI_1234 ...), which stays the same from the
//     raw to the select whatever is put before or after it, and which raw each select came from.
//   - GoodbyeExample: one face somebody judged - bad eyes (shut or looking down), bad face (mid-word,
//     distorted) or good. A training needs both sides; the trainings before alpha.172 held bad ones only.
//   - GoodbyeTest: how many known selects the drill would have thrown out, and how many known bad shots it
//     finds, rule by rule, as a short report without names or paths (the lab Macs are air-gapped: retyped).
// alpha.173 (user): a starred raw (any star) is known good like a select - somebody picked it on a first pass.
// It is counted in a column of its own, so both can be read.
// "Not selected" and "no star" are never counted as bad: most of those pictures are fine, only not the pick.

import Foundation

enum GoodbyeVerdict: String, Codable {
    case badEyes = "eyes", badFace = "face", good = "good"
    var title: String {
        switch self {
        case .badEyes: return "Bad eyes"
        case .badFace: return "Bad face"
        case .good: return "Good"
        }
    }
}

struct GoodbyeExample: Codable, Equatable {
    var id: String                      // its face picture: Goodbye/Examples/<id>.jpg
    var key: String                     // GoodbyeExample.key(path): a RAW and its JPEG are one picture
    var name: String
    var verdict: GoodbyeVerdict
    var source: String                  // "teach", "unmark", "class" (a colour class), "star" or "select"
    var job: String                     // the folder it is in: a training and its exam never share a job
    var added: Double
    var faceWidth: Int = 0              // the face's width in the pixels the example was cut from
    var yaw: Float? = nil

    /// The same for a RAW, its JPEG and its sidecar.
    static func key(_ path: String) -> String {
        let n = Paths.lastComponent(path)
        let known = { (s: String) in PhotoFormats.isImage(s) || PhotoFormats.isSidecar(s) }
        return Paths.join(Paths.parent(path), FaceWalk.baseName(n, known: known)).lowercased()
    }

    /// What was said by hand counts more than a colour class, a colour class more than a star or "it was selected".
    static func rank(_ source: String) -> Int {
        switch source {
        case "teach", "unmark": return 3
        case "class": return 2
        default: return 1
        }
    }

    /// `new` put into `list`: one example per picture. The later one wins, but never over a stronger source.
    /// Returns the examples that are no longer used (their pictures can go).
    static func merge(_ new: [GoodbyeExample], into list: inout [GoodbyeExample]) -> [GoodbyeExample] {
        var at: [String: Int] = [:]
        for (i, e) in list.enumerated() { at[e.key] = i }
        var dropped: [GoodbyeExample] = []
        for e in new {
            if let i = at[e.key] {
                if list[i].id == e.id { continue }
                if rank(e.source) >= rank(list[i].source) { dropped.append(list[i]); list[i] = e } else { dropped.append(e) }
            } else {
                at[e.key] = list.count
                list.append(e)
            }
        }
        return dropped
    }

    /// "12 bad eyes, 8 bad face, 40 good"
    static func summary(_ list: [GoodbyeExample]) -> String {
        func n(_ v: GoodbyeVerdict) -> Int { return list.filter { $0.verdict == v }.count }
        return "\(n(.badEyes)) bad eyes, \(n(.badFace)) bad face, \(n(.good)) good"
    }
}

enum ShotNumber {
    /// A picture as the matching sees it. captured: seconds, only compared with others of the same list.
    struct Shot {
        var base: String                // the file name without its extension(s)
        var captured: Double?
        init(_ base: String, _ captured: Double? = nil) { self.base = base; self.captured = captured }
    }

    private static let dji = try! NSRegularExpression(pattern: "DJI_[0-9]{14}_[0-9]{4}(?![0-9])")
    // The DCF rule every camera follows: up to four free characters, then four digits.
    private static let dcf = try! NSRegularExpression(pattern: "[A-Z0-9_]{3,4}[0-9]{4}(?![0-9])")

    /// Every camera number a name could hold, in reading order, without underscores: "Gala_DSC1234_v2" -> ["DSC1234"].
    static func all(_ base: String) -> [String] {
        var s = base.uppercased() as NSString
        var out: [(Int, String)] = []
        for m in dji.matches(in: s as String, range: NSRange(location: 0, length: s.length)).reversed() {
            out.append((m.range.location, s.substring(with: m.range)))
            s = s.replacingCharacters(in: m.range, with: String(repeating: " ", count: m.range.length)) as NSString
        }
        for m in dcf.matches(in: s as String, range: NSRange(location: 0, length: s.length)) {
            let t = s.substring(with: m.range)
            guard t.dropLast(4).contains(where: { $0 >= "A" && $0 <= "Z" }) else { continue }      // a date, not a camera
            out.append((m.range.location, t))
        }
        return out.sorted { $0.0 < $1.0 }.map { $0.1.replacingOccurrences(of: "_", with: "") }
    }

    /// A raw's own number: the last one in its name.
    static func of(_ base: String) -> String? { return all(base).last }

    struct Matches {
        var selected = Set<Int>()       // raws that became a select
        var unclear = Set<Int>()        // raws with the same number, and no capture time to tell them apart
        var found = 0                   // selects whose raw was found
        var notFound = 0
        var unclearSelects = 0
    }

    /// Which raw each select came from. Camera numbers start again after 9999 and two cameras can share
    /// them: then the capture time decides (2 seconds), and without one nothing is claimed.
    static func match(selects: [Shot], raws: [Shot]) -> Matches {
        var byNumber: [String: [Int]] = [:], byBase: [String: [Int]] = [:]
        for (i, r) in raws.enumerated() {
            if let n = of(r.base) { byNumber[n, default: []].append(i) }
            byBase[r.base.lowercased(), default: []].append(i)
        }
        var out = Matches()
        for s in selects {
            var hits = byBase[s.base.lowercased()] ?? []
            if hits.isEmpty {
                search: for n in all(s.base).reversed() {
                    var t = n
                    while t.count >= 7 {                    // "JobDSC1234" -> BDSC1234 -> DSC1234
                        if let h = byNumber[t] { hits = h; break search }
                        t = String(t.dropFirst())
                    }
                }
            }
            if hits.count > 1, let c = s.captured {
                let near = hits.filter { raws[$0].captured.map { abs($0 - c) <= 2 } ?? false }
                if !near.isEmpty { hits = near.count == 1 || Set(near.map { raws[$0].base.lowercased() }).count == 1 ? [near[0]] : near }
            }
            switch hits.count {
            case 0: out.notFound += 1
            case 1: out.found += 1; out.selected.insert(hits[0])
            default: out.unclearSelects += 1; out.unclear.formUnion(hits)
            }
        }
        out.unclear.subtract(out.selected)
        return out
    }

    /// "2026:11:29 14:05:09" -> seconds (the camera's clock, no time zone); nil when it is not a date.
    static func seconds(exif: String?) -> Double? {
        guard let s = exif else { return nil }
        let n = s.split(whereSeparator: { !($0 >= "0" && $0 <= "9") }).prefix(6).compactMap { Int($0) }
        guard n.count == 6, n[0] > 1900, (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        // Days since 1970 (Hinnant's civil-day algorithm).
        let y = n[1] <= 2 ? n[0] - 1 : n[0]
        let era = y / 400, yoe = y - era * 400
        let doy = (153 * (n[1] + (n[1] > 2 ? -3 : 9)) + 2) / 5 + n[2] - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
        return Double(days) * 86_400 + Double(n[3] * 3600 + n[4] * 60 + n[5])
    }
}

/// One finished job as the test saw it.
struct GoodbyeTestJob {
    /// What is known about a picture. nil: nothing (not selected, not marked) - never counted as bad.
    enum Truth {
        case select, starred, good, badEyes, badFace
        var isGood: Bool { return self == .select || self == .starred || self == .good }
    }

    /// marked: said by hand or with a colour class. A picture marked bad stays bad, selected or starred or not.
    static func truth(marked: GoodbyeVerdict?, selected: Bool, stars: Int) -> Truth? {
        if marked == .badEyes { return .badEyes }
        if marked == .badFace { return .badFace }
        if selected { return .select }
        if stars > 0 { return .starred }
        return marked == .good ? .good : nil
    }

    var pictures: [DrillPicture] = []
    var truth: [Truth?] = []
    var unreadable = 0
    var selects = 0                     // files in the selects folder, one per picture
    var notFound = 0                    // selects without a raw here
    var unclear = 0                     // selects with more than one possible raw
}

enum GoodbyeTest {
    struct Rule {
        var name: String
        var settings: GoodbyeSettings
        var training: GoodbyeTraining? = nil
    }

    struct Tally: Equatable {
        var selects = 0, selectsOf = 0
        var starred = 0, starredOf = 0
        var good = 0, goodOf = 0
        var eyes = 0, eyesOf = 0
        var face = 0, faceOf = 0
        var other = 0, otherOf = 0
    }

    static func nothing() -> GoodbyeSettings {
        var s = GoodbyeSettings()
        s.closedEyes = false; s.lookAway = false; s.blurry = false; s.exposure = false; s.unusual = false
        return s
    }

    /// Each rule on its own with the drill's limits (also those not ticked), then the drill as it is set.
    static func rules(_ s: GoodbyeSettings, training: GoodbyeTraining?) -> [Rule] {
        func one(_ name: String, _ f: (inout GoodbyeSettings) -> Void) -> Rule {
            var r = nothing()
            r.eyeLimit = s.eyeLimit; r.sharpLimit = s.sharpLimit; r.yawLimit = s.yawLimit; r.minFace = s.minFace
            r.unusualLevel = s.unusualLevel; r.names = s.names
            f(&r)
            return Rule(name: name, settings: r)
        }
        var out = [Rule(name: "AS SET", settings: s, training: training),
                   one("EYES", { $0.closedEyes = true }), one("BLUR", { $0.blurry = true }),
                   one("AWAY", { $0.lookAway = true }), one("UNUSUAL", { $0.unusual = true })]
        if let t = training { var r = one("TRAINING", { _ in }); r.training = t; out.append(r) }
        return out
    }

    /// Pictures the rule marks, per job (a person is only compared with their own frames of the same job).
    static func marked(_ jobs: [GoodbyeTestJob], _ r: Rule) -> [[Int: [String]]] {
        return jobs.map { GoodbyeJudge.decide($0.pictures, r.settings, unusualLimit: r.settings.unusualLimit, training: r.training) }
    }

    static func tally(_ jobs: [GoodbyeTestJob], _ marks: [[Int: [String]]]) -> Tally {
        var t = Tally()
        for (j, job) in jobs.enumerated() {
            for i in job.pictures.indices {
                let hit = marks[j][i] == nil ? 0 : 1
                switch job.truth[i] {
                case .select?: t.selectsOf += 1; t.selects += hit
                case .starred?: t.starredOf += 1; t.starred += hit
                case .good?: t.goodOf += 1; t.good += hit
                case .badEyes?: t.eyesOf += 1; t.eyes += hit
                case .badFace?: t.faceOf += 1; t.face += hit
                case nil: t.otherOf += 1; t.other += hit
                }
            }
        }
        return t
    }

    /// The person the picture is about: the biggest face.
    static func speaker(_ p: DrillPicture) -> DrillFace? { return p.faces.max { $0.widthShare < $1.widthShare } }

    static let straight: Float = 20     // degrees left or right that still count as straight on

    /// How many of the speaker's eyes would go at `limit`: known good ones and known bad ones, one head direction.
    static func eyes(_ jobs: [GoodbyeTestJob], limit: Float, turned: Bool) -> (good: Int, goodOf: Int, bad: Int, badOf: Int) {
        var r = (good: 0, goodOf: 0, bad: 0, badOf: 0)
        for job in jobs {
            for (i, p) in job.pictures.enumerated() {
                guard let t = job.truth[i], let f = speaker(p), f.eye >= 0, let yaw = f.yaw, (abs(yaw) > straight) == turned else { continue }
                let hit = f.eye <= limit ? 1 : 0
                switch t {
                case .select, .starred, .good: r.goodOf += 1; r.good += hit
                case .badEyes: r.badOf += 1; r.bad += hit
                case .badFace: break
                }
            }
        }
        return r
    }

    static func percent(_ n: Int, _ of: Int) -> String { return of == 0 ? "-" : String(format: "%.1f%%", 100 * Double(n) / Double(of)) }

    /// What the selects and the starred shots say. With none lost, how much could still hide behind luck (the rule of three, 95 %).
    static func verdict(_ t: Tally) -> String {
        let n = t.selects + t.starred, of = t.selectsOf + t.starredOf
        if of == 0 { return "No selects or starred shots found: nothing says how many good shots it would lose." }
        if n == 0 {
            return String(format: "None lost of %d selects and starred shots. The real loss could still be up to %.1f%%.", of, min(100, 300 / Double(of)))
        }
        return "\(n) of \(of) selects and starred shots lost (\(percent(n, of)))."
    }

    private static func pad(_ s: String, _ n: Int, left: Bool = false) -> String {
        let fill = String(repeating: " ", count: max(1, n - s.count))
        return left ? fill + s : s + fill
    }

    /// The report: short, no names, no paths.
    static func report(_ jobs: [GoodbyeTestJob], settings s: GoodbyeSettings, training: GoodbyeTraining?, version: String) -> String {
        func sum(_ f: (GoodbyeTestJob) -> Int) -> Int { return jobs.reduce(0) { $0 + f($1) } }
        let pics = sum { $0.pictures.count }
        let faces = sum { j in j.pictures.filter { !$0.faces.isEmpty }.count }
        let rs = rules(s, training: training)
        let ts = rs.map { tally(jobs, marked(jobs, $0)) }
        var l = ["GOODBYE TEST " + version]
        l.append("JOBS \(jobs.count)  PICTURES \(pics)  WITH A FACE \(faces)  UNREADABLE \(sum { $0.unreadable })")
        l.append("SELECTS \(sum { $0.selects })  NO RAW \(sum { $0.notFound })  UNCLEAR \(sum { $0.unclear })")
        var limits = String(format: "LIMITS eyes %.3f  blur %.0f  away %.0f  min face %.0f%%  unusual %@", s.eyeLimit, s.sharpLimit, s.yawLimit, s.minFace * 100,
                            s.unusual ? "on" : "off")
        if training != nil { limits += "  training on" }
        l.append(limits)
        l.append("")
        l.append("MARKED BY   SELECTS      STARRED      GOOD         BAD EYES     BAD FACE     UNKNOWN")
        for (r, t) in zip(rs, ts) {
            let cells = [(t.selects, t.selectsOf), (t.starred, t.starredOf), (t.good, t.goodOf), (t.eyes, t.eyesOf), (t.face, t.faceOf), (t.other, t.otherOf)]
            l.append(pad(r.name, 12) + cells.map { pad("\($0.0)/\($0.1)", 13) }.joined().trimmingCharacters(in: .whitespaces))
        }
        l.append("")
        l.append("EYE LIMIT   STRAIGHT good lost, bad found   TURNED good lost, bad found")
        for e in [0.18, 0.20, 0.22, 0.24, 0.26] as [Float] {
            let a = eyes(jobs, limit: e, turned: false), b = eyes(jobs, limit: e, turned: true)
            l.append(pad(String(format: "%.2f", e), 12) + pad("\(a.good)/\(a.goodOf), \(a.bad)/\(a.badOf)", 32) + "\(b.good)/\(b.goodOf), \(b.bad)/\(b.badOf)")
        }
        if jobs.count > 1 {
            l.append("")
            l.append("JOB  PICTURES  SELECTS LOST  STARRED LOST  BAD FOUND")
            for (i, j) in jobs.enumerated() {
                let t = tally([j], marked([j], rs[0]))
                l.append(pad("\(i + 1)", 5) + pad("\(j.pictures.count)", 10) + pad("\(t.selects)/\(t.selectsOf)", 14) + pad("\(t.starred)/\(t.starredOf)", 14) + "\(t.eyes + t.face)/\(t.eyesOf + t.faceOf)")
            }
        }
        l.append("")
        l.append(verdict(ts[0]))
        return l.joined(separator: "\n") + "\n"
    }

    /// Known good pictures the drill, as it is set, would mark: (job, picture, why).
    static func mistakes(_ jobs: [GoodbyeTestJob], settings s: GoodbyeSettings, training: GoodbyeTraining?) -> [(job: Int, picture: Int, why: [String])] {
        let m = marked(jobs, Rule(name: "", settings: s, training: training))
        var out: [(job: Int, picture: Int, why: [String])] = []
        for (j, job) in jobs.enumerated() {
            for i in job.pictures.indices {
                guard let why = m[j][i], let t = job.truth[i], t.isGood else { continue }
                out.append((job: j, picture: i, why: why))
            }
        }
        return out
    }
}
