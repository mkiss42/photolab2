// FaceSelfTest.swift  (PhotoLab P22)
// --facetest [MODELS PICTURE] - the face database always (made-up vectors); the engine too when
// CI (or anyone) gives the buffalo_l folder and InsightFace's group test picture (6 faces).

import Foundation
import AppKit

final class FaceSelfTest {
    let files: AppFiles
    private let report = Report(title: "PhotoLab Face Self-Test")
    private(set) var passed = 0
    private(set) var failed = 0

    init(files: AppFiles) { self.files = files }

    private func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
        if ok { passed += 1; report.add("PASS \(code) \(what)") } else {
            failed += 1
            report.add("FAIL \(code) \(what)" + (detail.isEmpty ? "" : " -- \(detail)"))
        }
    }

    private func randomVector(_ seed: inout UInt64) -> [Float] {
        var v = [Float](repeating: 0, count: 512)
        for i in 0..<512 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            v[i] = Float(Int64(bitPattern: seed >> 11) % 2000) / 1000 - 1
        }
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return v.map { $0 / n }
    }

    /// A vector close to v (distance about `d`).
    private func near(_ v: [Float], _ seed: inout UInt64, _ amount: Float) -> [Float] {
        let r = randomVector(&seed)
        let m = zip(v, r).map { $0 + amount * $1 }
        let n = sqrt(m.reduce(0) { $0 + $1 * $1 })
        return m.map { $0 / n }
    }

    func run(models: String?, picture: String?, appVersion: String) -> String {
        report.add("App version: \(appVersion)")
        let dir = Paths.join(files.cachesDir, "facetest-\(Ascii.fileStamp())")
        _ = files.makeDir(dir)
        defer { files.removeOwned(dir) }

        // ---- The database, with made-up vectors.
        var seed: UInt64 = 42
        let a = randomVector(&seed), b = randomVector(&seed)
        let p1 = Paths.join(dir, "one.sqlite")
        let db = FaceDB(path: p1, origin: "MAC-ONE", files: files)
        check("T-FACE-1", "an empty database matches nobody", !db.match(a).isMatch && db.match(a).person == nil)
        db.addFace(person: "Ann Example", vector: a, source: "test")
        db.addFace(person: "Bob Example", vector: b, source: "test")
        db.addFace(person: "ann example", vector: near(a, &seed, 0.3), source: "test")
        let ma = db.match(near(a, &seed, 0.2)), mb = db.match(b), mx = db.match(randomVector(&seed))
        check("T-FACE-2", "a face like Ann's is Ann, Bob's is Bob, a stranger nobody; one person per name (any case)",
              ma.isMatch && ma.person?.name == "Ann Example" && mb.isMatch && mb.person?.name == "Bob Example" && !mx.isMatch
                && db.livePeople.count == 2 && db.liveFaceCount == 3,
              "\(ma.person?.name ?? "-") \(ma.distance) / \(mb.person?.name ?? "-") / stranger \(mx.isMatch) \(mx.distance) / \(db.livePeople.count) people")
        let annID = db.person(named: "Ann Example")?.id ?? "", bobID = db.person(named: "Bob Example")?.id ?? ""
        db.renamePerson(bobID, to: "Robert Example")
        db.merge(bobID, into: annID)
        let mm = db.match(b)
        check("T-FACE-3", "rename, then merge: Bob's faces are Ann's now", mm.person?.name == "Ann Example" && db.livePeople.count == 1,
              "\(mm.person?.name ?? "-") \(db.livePeople.count)")
        // Kept in the file: a database opened again is the same.
        let again = FaceDB(path: p1, origin: "MAC-ONE", files: files)
        check("T-FACE-4", "the database file opened again gives the same people and faces",
              again.livePeople.map { $0.name } == db.livePeople.map { $0.name } && again.liveFaceCount == db.liveFaceCount)
        // A second Mac: export, import, changes both ways, nothing applied twice.
        let exp = Paths.join(dir, "export.plfaces")
        _ = files.writeText(db.exportText(), to: exp)
        let p2 = Paths.join(dir, "two.sqlite")
        let db2 = FaceDB(path: p2, origin: "MAC-TWO", files: files)
        let n1 = db2.merge(records: FaceDB.records(fromFile: exp) ?? [])
        let n1again = db2.merge(records: FaceDB.records(fromFile: exp) ?? [])
        db2.addFace(person: "Cy Example", vector: randomVector(&seed), source: "road")
        _ = files.writeText(db2.exportText(), to: Paths.join(dir, "road.plfaces"))
        let n2 = db.merge(records: FaceDB.records(fromFile: Paths.join(dir, "road.plfaces")) ?? [])
        check("T-FACE-5", "road database: imported once (again = nothing new), a change made on the road comes back home",
              n1 > 0 && n1again == 0 && n2 == 2 && db.person(named: "Cy Example") != nil && db.livePeople.count == 2,
              "n1 \(n1) again \(n1again) n2 \(n2) people \(db.livePeople.count)")
        db.deletePerson(db.person(named: "Cy Example")?.id ?? "")
        check("T-FACE-6", "deleting a person: their faces match nobody", db.person(named: "Cy Example") == nil && db.livePeople.count == 1)
        check("T-FACE-7", "a file that is not a face database is refused", FaceDB.records(fromFile: Paths.join(dir, "none")) == nil)
        // alpha.27 kept the records in faces.plfaces: a new database next to it takes them over once.
        let old = Paths.join(dir, "old")
        _ = files.makeDir(old)
        _ = files.writeText(db.exportText(), to: Paths.join(old, "faces.plfaces"))
        let took = FaceDB(path: Paths.join(old, FaceDB.fileName), origin: "MAC-ONE", files: files)
        let took2 = FaceDB(path: Paths.join(old, FaceDB.fileName), origin: "MAC-ONE", files: files)
        check("T-FACE-8", "the alpha.27 file is taken over once; the SQLite database opened again has the same",
              took.livePeople.map { $0.name } == db.livePeople.map { $0.name } && took2.liveFaceCount == db.liveFaceCount,
              "\(took.livePeople.map { $0.name }) vs \(db.livePeople.map { $0.name })")
        // Numbering goes on after reopening: a new change on this Mac never reuses a number.
        took2.addFace(person: "Dee Example", vector: randomVector(&seed), source: "test")
        let took3 = FaceDB(path: Paths.join(old, FaceDB.fileName), origin: "MAC-ONE", files: files)
        check("T-FACE-9", "after reopening, new changes get new numbers (nothing lost or replaced)",
              took3.person(named: "Dee Example") != nil && took3.livePeople.count == db.livePeople.count + 1)

        // ---- The Faces window's queue, grabs and picture choice (FaceWork.swift).
        let wl = FaceWorkList()
        let mk = { (i: Int) in FaceWorkItem(id: i, path: "/Volumes/Share/Job/\(i).jpg", screen: false) }
        let started = wl.add((1...5).map(mk))
        let second = wl.add([mk(6)])                       // a worker runs: no second one
        let firstOut = wl.next()?.id
        wl.bump(4)                                        // clicked in the filmstrip
        _ = wl.add([FaceWorkItem(id: 9, path: "/tmp/s.png", screen: true)], front: true)   // a screen grab
        let order = [wl.next()?.id, wl.next()?.id]
        let stopped = wl.stop().map { $0.id }
        let afterStop = wl.next() == nil && wl.add([mk(7)])   // the worker ended; a new add starts one
        check("T-FACE-14", "queue: one worker; screen grab and clicked picture first; Stop takes the rest off",
              started && !second && firstOut == 1 && order == [9, 4] && stopped == [2, 3, 5, 6] && afterStop,
              "\(started) \(second) \(String(describing: firstOut)) \(order) \(stopped) \(afterStop)")
        let g = FaceGrab.rect(box: [100, 100, 200, 220], width: 1000, height: 800)
        let edge = FaceGrab.rect(box: [0, 0, 50, 60], width: 120, height: 100)
        check("T-FACE-15", "Save Grabs crop: the face tool's head-and-shoulders box, kept inside the picture",
              g == [60, 52, 180, 235] && edge == [0, 0, 70, 93], "\(g) \(edge)")
        let chosen = FacePictures.choose(["/V/Job/A.NEF", "/V/Job/A.JPG", "/V/Job/B.NEF", "/V/Job/C.jpg", "/V/Job/a.xmp.jpg"],
                                         isRaw: { PhotoFormats.isRaw(Paths.lastComponent($0)) })
        check("T-FACE-16", "one picture per RAW+JPEG pair (the JPEG), selection order kept",
              chosen == ["/V/Job/A.JPG", "/V/Job/B.NEF", "/V/Job/C.jpg", "/V/Job/a.xmp.jpg"], "\(chosen)")

        // ---- The face tool's rules (FaceRules.swift).
        let rules = FaceRules.accept(distance: 0.3, score: 0.9, eyesInside: true) &&
            !FaceRules.accept(distance: 0.65, score: 0.9, eyesInside: true) &&          // too far
            !FaceRules.accept(distance: 0.45, score: 0.6, eyesInside: true) &&          // weak detection, not close
            FaceRules.accept(distance: 0.35, score: 0.6, eyesInside: true) &&
            !FaceRules.accept(distance: 0.2, score: 0.5, eyesInside: true) &&           // very weak detection
            !FaceRules.accept(distance: 0.3, score: 0.75, eyesInside: false) &&         // bogus face
            FaceRules.accept(distance: 0.3, score: 0.85, eyesInside: false) &&          // ...unless very sure
            !FaceRules.accept(distance: 0.3, score: 0.75, eyesInside: nil)
        check("T-FACE-17", "names only by the face tool's rules (distance, detection score, bogus-face check)", rules)
        let sq: [(Double, Double)] = [(0, 0), (10, 0), (10, 10), (0, 10)]
        let pd = [FaceRules.polygonDistance(sq, (5, 5)), FaceRules.polygonDistance(sq, (5, -3)), FaceRules.polygonDistance(sq, (12, 5))]
        let eyeOpen: [[Float]] = [[0, 0, 0], [3, -2, 0], [7, -2, 0], [10, 0, 0], [7, 2, 0], [3, 2, 0]]
        let eyeShut: [[Float]] = [[0, 0, 0], [3, -0.5, 0], [7, -0.5, 0], [10, 0, 0], [7, 0.5, 0], [3, 0.5, 0]]
        check("T-FACE-18", "eye aspect ratio (open 0.4, closed 0.1) and the polygon distance (cv2's)",
              abs(FaceRules.ear(eyeOpen) - 0.4) < 0.001 && FaceRules.eye(FaceRules.ear(eyeOpen)) == .open &&
              FaceRules.eye(FaceRules.ear(eyeShut)) == .closed && pd == [5, -3, -2], "\(pd)")
        // Pose: a made-up face turned by known angles comes back as those angles.
        var mean: [[Double]] = []
        var ps: UInt64 = 7
        for _ in 0..<68 { mean.append((0..<3).map { _ in Double(randomVector(&ps)[0]) * 100 }) }
        let (ax, ay, az) = (10.0 * Double.pi / 180, -20.0 * Double.pi / 180, 5.0 * Double.pi / 180)
        func rot(_ p: [Double]) -> [Float] {
            // R = Rz * Ry * Rx (matrix2angle's order), then scale 2 and a shift.
            let (cx, sx, cy, sy, cz, sz) = (cos(ax), sin(ax), cos(ay), sin(ay), cos(az), sin(az))
            let r: [[Double]] = [[cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx],
                                 [sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx],
                                 [-sy, cy * sx, cy * cx]]
            return (0..<3).map { k in Float(2 * (r[k][0] * p[0] + r[k][1] * p[1] + r[k][2] * p[2]) + [50, 60, 0][k]) }
        }
        let pose = FaceRules.pose(mean: mean, lmk: mean.map(rot)) ?? []
        check("T-FACE-19", "head pose from the 68 points: pitch 10, yaw -20, roll 5 found again",
              pose.count == 3 && abs(pose[0] - 10) < 0.1 && abs(pose[1] + 20) < 0.1 && abs(pose[2] - 5) < 0.1, "\(pose)")

        // ---- The Goodbye Drill's rules.
        var gs = GoodbyeSettings()
        let open = GoodbyeFace(eye: 0.31, yaw: 5, sharpness: 120, widthShare: 0.2, name: "Ann Example")
        let shut = GoodbyeFace(eye: 0.22, yaw: -40, sharpness: 20, widthShare: 0.2, name: "Bob Example")
        let tiny = GoodbyeFace(eye: 0.1, yaw: 0, sharpness: 10, widthShare: 0.01, name: nil)
        let r1 = GoodbyeRules.reasons([open, shut], meanLuma: 120, burnt: 0, gs)              // Bob's eyes
        let r2 = GoodbyeRules.reasons([open], meanLuma: 120, burnt: 0, gs)                    // keep
        gs.names = ["ann example"]
        let r3 = GoodbyeRules.reasons([open, shut], meanLuma: 120, burnt: 0, gs)              // only Ann: keep
        gs.names = []; gs.minFace = 0.05
        let r4 = GoodbyeRules.reasons([open, tiny], meanLuma: 120, burnt: 0, gs)              // tiny face left out
        gs.minFace = 0; gs.lookAway = true; gs.blurry = true; gs.exposure = true
        let r5 = GoodbyeRules.reasons([shut], meanLuma: 20, burnt: 0.1, gs)                   // all five
        var flat = [Float](repeating: 100, count: 400), edgy = flat
        for i in stride(from: 0, to: 400, by: 2) { edgy[i] = 200 }
        check("T-FACE-21", "Goodbye Drill: closed eyes (0.25), only named people, small faces left out, looking away, blur, exposure",
              r1.count == 1 && r1[0].hasPrefix("eyes closed: Bob") && r2.isEmpty && r3.isEmpty && r4.isEmpty && r5.count == 5 &&
              GoodbyeRules.sharpness(flat, 20, 20) == 0 && GoodbyeRules.sharpness(edgy, 20, 20) > 1000,
              "\(r1) \(r2) \(r3) \(r4) \(r5)")
        // Folder walk: one group per name, the JPEG read, the sidecar with it, hidden files and skipped folders out.
        let walk = Paths.join(dir, "walk")
        _ = files.makeDir(Paths.join(walk, "sub"))
        _ = files.makeDir(Paths.join(walk, "sub_faces"))
        for n in ["A.NEF", "A.JPG", "A.NEF.xmp", "B.jpg", ".C.jpg", "notes.txt", "sub/D.tif", "sub_faces/E.png"] { _ = files.writeText("x", to: Paths.join(walk, n)) }
        let gr = FaceWalk.groups(walk, skip: { $0.hasSuffix("_faces") }, isRaw: { PhotoFormats.isRaw($0) }, isImage: { PhotoFormats.isImage($0) },
                                 isSidecar: { PhotoFormats.isSidecar($0) })
        let gnames = gr.map { Paths.lastComponent($0.primary) + ":" + String($0.members.count) }
        check("T-FACE-22", "folder tools: pictures by name (A.JPG with its NEF and sidecar), names from files, Persons Shown added once",
              gnames == ["A.JPG:3", "B.jpg:1", "D.tif:1"] && FaceWalk.nameFromFile("Ann_Example_02.png") == "Ann Example" &&
              FaceWalk.appendPersons(["Ann Example"], ["ann example", "Bob Example"]) == ["Ann Example", "Bob Example"] &&
              FaceWalk.names(" Ann Example,  Bob Example ,") == ["Ann Example", "Bob Example"], "\(gnames)")

        // alpha.61: a tree looked at again lists only the folders that changed.
        let walk2 = Paths.join(dir, "walk2")
        _ = files.makeDir(Paths.join(walk2, "a"))
        _ = files.makeDir(Paths.join(walk2, "b"))
        for n in ["X.jpg", "a/Y.jpg", "b/Z.jpg"] { _ = files.writeText("x", to: Paths.join(walk2, n)) }
        let tw = FolderTreeWatch(root: walk2)
        _ = tw.scan()
        let l1 = tw.listed
        _ = tw.scan()
        let l2 = tw.listed
        usleep(20_000)
        _ = files.writeText("x", to: Paths.join(walk2, "a/W.jpg"))
        let ws3 = tw.scan()
        let l3 = tw.listed
        let g3 = FaceWalk.groups(listing: ws3, isRaw: { PhotoFormats.isRaw($0) }, isImage: { PhotoFormats.isImage($0) },
                                 isSidecar: { PhotoFormats.isSidecar($0) }).map { Paths.lastComponent($0.primary) }
        check("T-FACE-32", "watching a tree: a round lists only the folders that changed (3, then 0, then 1) and finds the new picture",
              l1 == 3 && l2 == 0 && l3 == 1 && Set(g3) == ["X.jpg", "W.jpg", "Y.jpg", "Z.jpg"] && g3.count == 4, "\(l1) \(l2) \(l3) \(g3)")

        // alpha.88: watched folders: a quiet watched folder is reused without a request; a reported one is
        // listed again; folders are announced before they are listed (the watch starts first).
        var announced: [String] = []
        let tw2 = FolderTreeWatch(root: walk2)
        _ = tw2.scan(willList: { announced.append($0) })
        _ = files.writeText("x", to: Paths.join(walk2, "b/V.jpg"))
        let all = Set([walk2, Paths.join(walk2, "a"), Paths.join(walk2, "b")])
        let quiet = tw2.scan(trusted: all)
        let quietListed = tw2.listed
        let told = tw2.scan(trusted: all, relist: [Paths.join(walk2, "b")])
        let toldListed = tw2.listed
        let bNames = (told[Paths.join(walk2, "b")] ?? []).map { $0.name }.sorted()
        check("T-FACE-41", "watched tree: quiet watched folders reused with no request, a reported folder listed again, every folder announced before it is listed",
              Set(announced) == all && quietListed == 0 && (quiet[Paths.join(walk2, "b")] ?? []).count == 1 && toldListed == 1 && bNames == ["V.jpg", "Z.jpg"],
              "\(announced.count) \(quietListed) \(toldListed) \(bNames)")

        let people = ["Bob Bill Smith", "Bill Example", "Billie Jo Example", "Ann Billings", "Sybil Example", "Cy Example"]
        let s1 = NameMatch.suggest("bill", in: people), s2 = NameMatch.suggest("bi sm", in: people), s3 = NameMatch.suggest("byl", in: people)
        check("T-FACE-23", "name suggestions: \"bill\" finds Bob Bill Smith among the other Bills; words in any order; nothing for no match",
              s1 == ["Bill Example", "Billie Jo Example", "Ann Billings", "Bob Bill Smith"] && s2 == ["Bob Bill Smith"] && s3.isEmpty,
              "\(s1) \(s2) \(s3)")

        // ---- The Goodbye Drill over a job: unusual for that person, a training.
        func gface(_ open: Float, _ name: String) -> DrillFace {
            var f = DrillFace()
            f.geometry = [open, 0.9, 0, 0.02, 1.3, 0.4, 0.3, 0.3, 0, 0, 0]
            f.eye = 0.3
            f.name = name
            return f
        }
        var jobPics: [DrillPicture] = (0..<12).map { i in
            DrillPicture(path: "/Volumes/Share/Job/\(i).jpg", members: [], faces: [gface(0.05 + Float(i % 3) * 0.01, "Bob Example")], meanLuma: 120, burnt: 0)
        }
        jobPics[7].faces[0].geometry[0] = 0.6              // mouth wide open mid-word
        jobPics[9].faces[0].geometry[3] = -0.25            // corners pulled down (grimace)
        var ds = GoodbyeSettings()
        ds.unusual = true                                  // off by default since alpha.172
        let u = GoodbyeJudge.decide(jobPics, ds, unusualLimit: ds.unusualLimit, training: nil)
        var few = Array(jobPics.prefix(5)); few[2].faces[0].geometry[0] = 0.6
        let uFew = GoodbyeJudge.decide(few, ds, unusualLimit: ds.unusualLimit, training: nil)  // too few frames to say
        ds.unusual = false
        var tr = GoodbyeTraining(name: "Bob")
        tr.person = "Bob Example"
        var g10 = jobPics[10].faces[0].geometry; g10[1] = 1.15; g10[4] = 1.5      // wide mouth + jaw: odd, but under the limit
        jobPics[10].faces[0].geometry = g10
        tr.examples = [GoodbyeTraining.Example(picture: "bad.jpg", geometry: g10.enumerated().map { $0.offset == 1 ? $0.element + 0.02 : $0.element },
                                               clip: nil, thumb: nil, added: 0)]
        let t1 = GoodbyeJudge.decide(jobPics, ds, unusualLimit: 0, training: tr)
        tr.person = "Ann Example"
        let t2 = GoodbyeJudge.decide(jobPics, ds, unusualLimit: 0, training: tr)        // a training for someone else
        check("T-FACE-24", "Goodbye Drill: a mouth unusual for that person goes (not with too few frames); a training finds a face like its bad shots, only for its person",
              Set(u.keys) == [7, 9] && uFew.isEmpty && Set(t1.keys) == [10] && t2.isEmpty,
              "\(u) \(uFew) \(t1) \(t2)")

        // ---- alpha.172: Test on Finished Jobs and the taught faces.
        GoodbyeTestCheck.run { c, w, ok, d in check(c, w, ok, d) }

        // ---- Review Unknown Faces: faces grouped by person.
        var cseed: UInt64 = 99
        let pa = randomVector(&cseed), pb = randomVector(&cseed)
        func nearTo(_ v: [Float], _ k: Float) -> [Float] {
            let n = randomVector(&cseed)
            let m = zip(v, n).map { $0 + k * $1 }
            let l = m.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return m.map { $0 / l }
        }
        var cs: [FaceCluster] = []
        let clusterOrder = [nearTo(pa, 0.5), nearTo(pb, 0.5), nearTo(pa, 0.5), nearTo(pa, 0.5), nearTo(pb, 0.5), randomVector(&cseed)]
        for (i, v) in clusterOrder.enumerated() { FaceClustering.add(v, index: i, to: &cs) }
        check("T-FACE-26", "unknown faces grouped by person (3 of one, 2 of another, 1 stranger)",
              cs.map { $0.members } == [[0, 2, 3], [1, 4], [5]], "\(cs.map { $0.members })")

        // ---- alpha.58 (P20): the lab network.
        check("T-FACE-27", "lab network: SHA-256 and HMAC give the standard test vectors",
              LabHash.hex(LabHash.sha256(Array("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
                && LabHash.hex(LabHash.sha256([])) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
                && LabHash.hex(LabHash.sha256(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
                && LabHash.hex(LabHash.hmac(key: Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))) == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
                && LabHash.hex(LabHash.hmac(key: [UInt8](repeating: 0xaa, count: 131), Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8))) == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
        // Two Macs' face databases, kept the same through a real server on this Mac (any free port).
        let lab1 = FaceDB(path: Paths.join(dir, "lab1.sqlite"), origin: "MAC-LAB-1", files: files)
        let lab2 = FaceDB(path: Paths.join(dir, "lab2.sqlite"), origin: "MAC-LAB-2", files: files)
        var noticed = 0
        lab1.onLocalChange = { noticed += 1 }
        let la = randomVector(&seed), lb = randomVector(&seed)
        lab1.addFace(person: "Cleo Example", vector: la, source: "test")
        lab2.addFace(person: "cleo example", vector: near(la, &seed, 0.3), source: "test")      // named on both at once
        lab2.addFace(person: "Dan Example", vector: lb, source: "test")
        let srv = LabServer(identity: LabIdentity(id: "MAC-LAB-1", name: "One", code: "lab secret"))
        srv.handler = { m, p, _, _ in
            guard m == "changes.since" else { return m == "changes.notify" ? [:] : nil }
            var have: [String: Int] = [:]
            for (k, v) in p["have"] as? [String: Any] ?? [:] { have[k] = (v as? NSNumber)?.intValue ?? 0 }
            let r = lab1.records(after: have, limit: p["limit"] as? Int ?? 500)
            return ["records": r.records, "more": r.more]
        }
        var heardPeer = ""
        srv.onPeer = { id, _, host, port in heardPeer = "\(id) \(host) \(port)" }
        if srv.start(port: 0) {
            let me2 = LabIdentity(id: "MAC-LAB-2", name: "Two", code: "lab secret", port: 4242)
            let wrong = LabClient.call(host: "127.0.0.1", port: srv.port, me: LabIdentity(id: "MAC-X", name: "X", code: "guess"), method: "changes.since")
            let unknown = LabClient.call(host: "127.0.0.1", port: srv.port, me: me2, method: "files.delete")
            var wrongOK = false, unknownOK = false
            if case .failed(let w) = wrong { wrongOK = w == "code" }
            if case .failed(let w) = unknown { unknownOK = w == "unknown method" }
            check("T-FACE-28", "lab network: nothing is answered without the lab code; unknown requests are refused",
                  wrongOK && unknownOK && srv.refused == 1, "\(wrong) \(unknown)")
            // Pull in rounds of 1 record (paging), then both ways.
            var rounds = 0, got = 0
            while rounds < 20 {
                rounds += 1
                guard case .ok(let r, let pid, _) = LabClient.call(host: "127.0.0.1", port: srv.port, me: me2, method: "changes.since",
                                                                   params: ["have": lab2.heads(), "limit": 1]), pid == "MAC-LAB-1" else { break }
                got += lab2.merge(records: r["records"] as? [[String: Any]] ?? [])
                if !(r["more"] as? Bool ?? false) { break }
            }
            let back = lab2.records(after: lab1.heads(), limit: 500)
            _ = lab1.merge(records: back.records)
            lab1.mergeSameNames()
            lab2.mergeSameNames()
            _ = lab2.merge(records: lab1.records(after: lab2.heads(), limit: 500).records)
            _ = lab1.merge(records: lab2.records(after: lab1.heads(), limit: 500).records)
            let names1 = lab1.livePeople.map { "\($0.name):\($0.faceCount)" }, names2 = lab2.livePeople.map { "\($0.name):\($0.faceCount)" }
            let m2 = lab2.match(near(la, &seed, 0.2))
            check("T-FACE-29", "lab network: two Macs end up with the same people and faces; one name named on both at once is one person",
                  got == 2 && names1 == names2 && names1.count == 2 && names1.contains("Dan Example:1") && m2.isMatch && lab1.heads() == lab2.heads()
                    && noticed >= 2, "got \(got) / \(names1) / \(names2) / noticed \(noticed)")
            let pt = [LabWire.parseTyped("edit-mac-3.local"), LabWire.parseTyped("10.0.4.21:51900"), LabWire.parseTyped("[fe80::1]:51900"),
                      LabWire.parseTyped("fe80::1")].map { $0.map { "\($0.host) \($0.port)" } ?? "-" }
            let ptBad = [LabWire.parseTyped(""), LabWire.parseTyped("a b"), LabWire.parseTyped("host:99999"), LabWire.parseTyped("smb://x")].allSatisfy { $0 == nil }
            check("T-FACE-34", "lab network: typed-in Macs are understood, and a Mac that asked is learned with its own port (other subnets)",
                  heardPeer == "MAC-LAB-2 127.0.0.1 4242"
                    && pt == ["edit-mac-3.local 51844", "10.0.4.21 51900", "fe80::1 51900", "fe80::1 51844"] && ptBad,
                  "\(heardPeer) / \(pt) / \(ptBad)")
            srv.stop()
        } else {
            check("T-FACE-28", "lab network: test server started", false)
        }
        // Newest rename wins, whichever arrives last.
        if let cleo = lab1.person(named: "Cleo Example")?.id {
            lab1.renamePerson(cleo, to: "Cleo Old")
            usleep(5000)
            lab2.renamePerson(cleo, to: "Cleo New")
            _ = lab1.merge(records: lab2.records(after: lab1.heads(), limit: 500).records)
            _ = lab2.merge(records: lab1.records(after: lab2.heads(), limit: 500).records)
            let again = FaceDB(path: Paths.join(dir, "lab2.sqlite"), origin: "MAC-LAB-2", files: files)
            check("T-FACE-30", "lab network: the newest rename wins on both Macs (and after reopening)",
                  lab1.people[cleo]?.name == "Cleo New" && lab2.people[cleo]?.name == "Cleo New" && again.people[cleo]?.name == "Cleo New",
                  "\(lab1.people[cleo]?.name ?? "-") \(lab2.people[cleo]?.name ?? "-") \(again.people[cleo]?.name ?? "-")")
        }
        // The same share on two Macs: mounted under other names, by name or address, or one folder deeper.
        let macA = [VolumeRecord(name: "Shoots", path: "/Volumes/Shoots", isLocal: false, isRoot: false, isRemovable: false,
                                 remountURL: "smb://fileserver.local/Shoots", source: "//anna@fileserver._smb._tcp.local/Shoots")]
        let macB = [VolumeRecord(name: "Shoots-1", path: "/Volumes/Shoots-1", isLocal: false, isRoot: false, isRemovable: false,
                                 remountURL: "smb://10.0.0.5/Shoots", source: "//bob@10.0.0.5/Shoots"),
                    VolumeRecord(name: "Job", path: "/Volumes/Job", isLocal: false, isRoot: false, isRemovable: false,
                                 remountURL: nil, source: "//bob@fileserver/Work/Job"),
                    VolumeRecord(name: "Disk", path: "/Volumes/Disk", isLocal: true, isRoot: false, isRemovable: true, remountURL: nil)]
        let sp = LabSharePath.from("/Volumes/Shoots/2026/Day 1/A_0001.CR3", volumes: macA)
        let deep = LabSharePath(host: "fileserver", share: "Work", rel: "Job/Edit/B.jpg")
        check("T-FACE-31", "lab network: a picture on a share is found under the other Mac's own mount (never a local disk; no '..')",
              sp?.local(volumes: macB) == "/Volumes/Shoots-1/2026/Day 1/A_0001.CR3" && deep.local(volumes: macB) == "/Volumes/Job/Edit/B.jpg"
                && LabSharePath.from("/Volumes/Disk/x.jpg", volumes: macB) == nil
                && LabSharePath(["host": "h", "share": "Shoots", "rel": "../etc"]) == nil,
              "\(sp?.local(volumes: macB) ?? "-") \(deep.local(volumes: macB) ?? "-")")

        func tcache2() -> PreviewCache { return PreviewCache(files: files, limitBytes: 1 << 20, folder: "LabThumbsTest2") }
        // alpha.62: shared thumbnails - answered from the cache only, same size or bigger, safe names.
        let tcache = PreviewCache(files: files, limitBytes: 1 << 20, folder: "LabThumbsTest")
        let jpg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 0xff, 0xd9])
        tcache.put(jpg, path: "/Volumes/Shoots-1/2026/X.jpg|512", size: 1000, modified: 5.5)
        let tfolder = LabSharePath(host: "fileserver", share: "Shoots", rel: "2026").dict
        let titems: [[Any]] = [["X.jpg", 1000.0, 5.5], ["Y.jpg", 10.0, 1.0], ["../X.jpg", 1000.0, 5.5], ["X.jpg", 999.0, 5.5]]
        let h256 = LabThumbs.shared.answer("thumbs.have", ["folder": tfolder, "px": 256, "items": titems], store: tcache, volumes: macB)?["have"] as? [[Int]] ?? []
        let h768 = LabThumbs.shared.answer("thumbs.have", ["folder": tfolder, "px": 768, "items": titems], store: tcache, volumes: macB)?["have"] as? [[Int]] ?? []
        let tget = LabThumbs.shared.answer("thumbs.get", ["folder": tfolder, "items": [["X.jpg", 1000.0, 5.5, 512], ["../X.jpg", 1000.0, 5.5, 512]]],
                                           store: tcache, volumes: macB)?["thumbs"] as? [[Any]] ?? []
        let tdata = (tget.first?[1] as? String).flatMap { Data(base64Encoded: $0) }
        check("T-FACE-33", "shared thumbnails: another Mac gets the cached one (same size or bigger), nothing for changed files or '..'",
              h256.count == 1 && h256[0] == [0, 512] && h768.isEmpty && tget.count == 1 && tdata == jpg,
              "\(h256) \(h768) \(tget.count)")
        _ = tcache.clear()

        // alpha.64 (P21): server mode - the shares this Mac serves, and thumbnails made here for others.
        let sharingOut = "List of Share Points\nname:\t\tShoots\npath:\t\t/Volumes/Drive/Shoots\n\tafp:\t{\n\t\tname:\tShoots\n\t\tshared:\t1\n\t}\n\tsmb:\t{\n\t\tname:\tShoots SMB\n\t\tshared:\t1\n\t}\n\nname:\t\tPublic\npath:\t\t/Users/someone/Public\n\tsmb:\t{\n\t\tname:\tPublic\n\t\tshared:\t0\n\t}\n\nname:\t\tWork\npath:\t\t/Volumes/Drive/Work\n"
        let parsed = ServedShares.parse(sharingOut)
        let servedRoot = Paths.join(dir, "served")
        _ = files.makeDir(Paths.join(servedRoot, "Shoots/2026"))
        _ = files.writeText("picture", to: Paths.join(servedRoot, "Shoots/2026/X.jpg"))
        var se: Int32 = 0
        let xst = Sys.lstatInfo(Paths.join(servedRoot, "Shoots/2026/X.jpg"), &se)
        let shares = [ServedShare(name: "Shoots", path: Paths.join(servedRoot, "Shoots"))]
        let sfolder = LabSharePath(host: "any-name", share: "shoots", rel: "2026").dict
        let sx = Double(xst?.size ?? 0), sm = xst?.modified ?? 0
        let sitems: [[Any]] = [["X.jpg", sx, sm + 0.0004], ["X.jpg", sx + 1, sm], ["../X.jpg", sx, sm], ["Gone.jpg", 1.0, 1.0]]
        var madeFor: [String] = []
        let fakeMake: (String, Int, Int64, Double) -> Data? = { p, px, _, _ in madeFor.append("\(Paths.lastComponent(p))|\(px)"); return Data("made".utf8) }
        let sh = LabThumbs.shared.answer("thumbs.have", ["folder": sfolder, "px": 300, "items": sitems], store: tcache2(), volumes: [],
                                         served: shares, workers: 1, make: fakeMake)?["have"] as? [[Int]] ?? []
        let sg = LabThumbs.shared.answer("thumbs.get", ["folder": sfolder, "items": sitems.map { $0 + [512] }], store: tcache2(), volumes: [],
                                         served: shares, workers: 1, make: fakeMake)?["thumbs"] as? [[Any]] ?? []
        check("T-FACE-35", "server mode: shares read from 'sharing -l' (SMB name, not unshared ones); a served folder's thumbnails are made here only for the same file",
              parsed == [ServedShare(name: "Shoots SMB", path: "/Volumes/Drive/Shoots"), ServedShare(name: "Work", path: "/Volumes/Drive/Work")]
                && ServedShares.local(LabSharePath(host: "h", share: "SHOOTS", rel: "2026/X.jpg"), in: shares) == Paths.join(servedRoot, "Shoots/2026/X.jpg")
                && ServedShares.local(LabSharePath(host: "h", share: "Other", rel: ""), in: shares) == nil
                && sh == [[0, 512]] && sg.count == 1 && (sg.first?[0] as? Int) == 0
                && (sg.first?[1] as? String).flatMap { Data(base64Encoded: $0) } == Data("made".utf8) && madeFor == ["X.jpg|512"],
              "\(parsed) / \(sh) / \(sg.count) / \(madeFor)")

        // alpha.66 (P21): picture details from the host - what travels, and what the host refuses.
        var pf = PhotoFacts()
        pf.rating = 4; pf.colorClass = 3; pf.label = "Yellow"; pf.camera = "Cam"; pf.width = 6000; pf.height = 4000
        pf.iso = 400; pf.fNumber = 2.8; pf.exposure = 0.004; pf.dateTaken = "2026:11:30 10:00:00"; pf.metadataDate = 1.5e9
        let pfBack = (try? JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: pf.labDict))) as? [String: Any]
        let pf2 = pfBack.flatMap { PhotoFacts(labDict: $0) }
        let notServed = RemoteFacts.answer(["folder": LabSharePath(host: "h", share: "Other", rel: "").dict, "items": [["X.jpg", sx, sm]]], served: shares)
        let wrongFile = RemoteFacts.answer(["folder": sfolder, "items": [["X.jpg", sx + 5, sm], ["../X.jpg", sx, sm]]], served: shares)
        check("T-FACE-36", "picture details from the host: the same values arrive; a folder it does not serve or another file gets nothing",
              pf2 == pf && pf2?.iso == 400 && pf2?.fNumber == 2.8 && pf2?.dateTaken == pf.dateTaken && pf2?.metadataDate == 1.5e9
                && PhotoFacts(labDict: ["w": 1, "h": 1, "r": 9])?.rating == nil
                && (notServed["serving"] as? Bool) == false && (wrongFile["serving"] as? Bool) == true
                && (wrongFile["facts"] as? [Any])?.isEmpty == true,
              "\(String(describing: pf2)) \(notServed) \(wrongFile)")

        // P25: CLIP's tokenizer (mechanics, on a tiny merge list) and the description store.
        if let tk = ClipTokenizer(merges: ["#version: 0.2", "h e", "l l", "he ll", "hell o</w>"]) {
            let enc = tk.encode("Hello,  World!")
            let ids = tk.ids("hello")
            check("T-FACE-37", "semantic search: CLIP's tokenizer merges as CLIP does (byte table, word ends, 77 ids padded with end-of-text)",
                  enc == [515, 267, 86, 78, 81, 75, 323, 256] && ids.count == 77 && Array(ids.prefix(3)) == [49406, 515, 49407] && ids.last == 49407
                    && ClipTokenizer.bytesToUnicode().count == 256 && Set(ClipTokenizer.bytesToUnicode()).count == 256
                    && SemanticSearch.prompt("dog") == "a photo of dog" && SemanticSearch.prompt("\"a dog\"") == "a dog",
                  "\(enc) \(Array(ids.prefix(4)))")
        } else {
            check("T-FACE-37", "semantic search: tokenizer made", false)
        }
        if let cs = ClipStore(path: Paths.join(dir, "clip/clip.sqlite"), files: files) {
            var v1 = [Float](repeating: 0, count: 512); v1[0] = 1
            var v2 = [Float](repeating: 0, count: 512); v2[1] = 1
            cs.put("/Volumes/Share/Job/A.jpg", size: 10, modified: 1.5, vector: v1)
            cs.put("/Volumes/Share/Job/B.jpg", size: 20, modified: 2.5, vector: v2)
            cs.put("/Volumes/Share/Other/C.jpg", size: 30, modified: 3.5, vector: v1)
            let got = cs.vectors(folder: "/Volumes/Share/Job", valid: ["/Volumes/Share/Job/A.jpg": (10, 1.5), "/Volumes/Share/Job/B.jpg": (20, 9.9)])
            var q = [Float](repeating: 0, count: 512); q[0] = 0.8; q[1] = 0.6
            let best = ClipStore.best(["a": 0.2, "b": 0.9, "c": 0.5, "d": 0.9], top: 3).map { $0.0 }
            let allJob = cs.all(folder: "/Volumes/Share/Job")
            check("T-FACE-38", "semantic search: descriptions remembered per folder, only while the picture is unchanged; best first",
                  got.count == 1 && got["/Volumes/Share/Job/A.jpg"] == v1 && abs(ClipStore.score(q, v1) - 0.8) < 1e-6 && best == ["b", "d", "c"]
                    && allJob.count == 2 && allJob["/Volumes/Share/Job/B.jpg"]?.0 == 20 && allJob["/Volumes/Share/Job/B.jpg"]?.1 == 2.5
                    && allJob["/Volumes/Share/Job/B.jpg"]?.2 == v2,
                  "\(got.keys.sorted()) \(best)")
        } else {
            check("T-FACE-38", "semantic search: description store opened", false)
        }

        // AI Models: dropped files and folders sorted into models PhotoLab uses and the rest.
        let mdrop = Paths.join(dir, "modeldrop")
        _ = files.makeDir(Paths.join(mdrop, "buffalo_l"))
        for n in ["buffalo_l/det_10g.onnx", "buffalo_l/w600k_r50.onnx", "buffalo_l/readme.txt", "clip-merges.txt", "notes.txt"] {
            _ = files.writeText("x", to: Paths.join(mdrop, n))
        }
        let sorted = AIModels.sort([Paths.join(mdrop, "buffalo_l"), Paths.join(mdrop, "clip-merges.txt"), Paths.join(mdrop, "notes.txt")])
        check("T-FACE-39", "AI Models: a dropped folder gives its model files; unknown dropped files are named, a folder's other files ignored",
              sorted.models.map { Paths.lastComponent($0) }.sorted() == ["clip-merges.txt", "det_10g.onnx", "w600k_r50.onnx"]
                && sorted.unknown == ["notes.txt"] && AIModels.knownNames.count == 7,
              "\(sorted.models.map { Paths.lastComponent($0) }) \(sorted.unknown)")

        // alpha.70: the FTP console's split view is never its own delegate (AppKit's sidebar
        // respondsToSelector: asks the delegate; a self-delegate recursed until the stack ran out).
        let ftpSplit = FTPSplit(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let unknownAnswer = ftpSplit.responds(to: NSSelectorFromString("photoLabNoSuchMessage:"))
        check("T-FACE-40", "FTP console split: its delegate is a separate object; asking about an unknown message answers no (no endless recursion)",
              ftpSplit.delegate != nil && (ftpSplit.delegate as AnyObject?) !== ftpSplit && !unknownAnswer)

        // ---- Export / Import PhotoLab Data.
        let local: [String: Any] = ["ingest.presets": ["A": 1], "photoSort": "name", "faces.origin": "MAC-ONE", "NSWindow Frame X": "1 2 3 4"]
        let imported: [String: Any] = ["ingest.presets": ["A": 2], "photoSort": "name", "goodbye.mark": 8, "faces.origin": "MAC-TWO",
                                       "NSWindow Frame X": "9", "recentFolders": ["/Volumes/Share/Job"]]
        let cmp = DataTransfer.compare(local: local, imported: imported).map { "\($0.key)=\($0.status.rawValue)" }
        check("T-FACE-25", "data import: this Mac's own settings never come in (face identity, windows, recents); new / same / different found",
              cmp == ["goodbye.mark=new", "ingest.presets=different", "photoSort=same"] &&
              DataTransfer.exportable(local).keys.sorted() == ["ingest.presets", "photoSort"] &&
              DataTransfer.importedName("Bob", taken: ["bob", "bob (imported)"]) == "Bob (imported 2)", "\(cmp)")

        // ---- The engine (CI gives the models and InsightFace's test picture).
        let ver = FaceEngine.runtimeVersion
        check("T-FACE-10", "the face engine (onnxruntime) is in this build", ver != nil, "no onnxruntime")
        if let m = models, let pic = picture, ver != nil {
            report.add("onnxruntime \(ver ?? "?")")
            let t0 = Date()
            let im = FacePixels.from(file: pic)
            let found = im.flatMap { FaceEngine.shared.faces(in: $0, models: m) } ?? []
            let secs = Date().timeIntervalSince(t0)
            let unit = found.allSatisfy { f in abs(sqrt(f.vector.reduce(0) { $0 + $1 * $1 }) - 1) < 0.001 && f.vector.count == 512 }
            check("T-FACE-11", "InsightFace's group picture: 6 faces with 512-number vectors (\(String(format: "%.2f", secs)) s)",
                  found.count == 6 && unit, "\(found.count) faces \(FaceEngine.shared.lastError)")
            if found.count >= 2, let im = im {
                let edb = FaceDB(path: Paths.join(dir, "engine.plfaces"), origin: "MAC-ENGINE", files: nil)
                edb.addFace(person: "Face One", vector: found[0].vector, source: "test")
                let self0 = edb.match(found[0].vector)
                let others = found.dropFirst().map { edb.match($0.vector) }
                check("T-FACE-12", "a stored face is found again; the 5 other people are not taken for it",
                      self0.isMatch && self0.distance < 0.01 && others.allSatisfy { !$0.isMatch },
                      "self \(self0.distance), others \(others.map { String(format: "%.2f", $0.distance) })")
                check("T-FACE-13", "a face picture for the panels can be made", FaceEngine.faceImage(im, points: found[0].points) != nil)
                if FaceEngine.shared.hasLandmarks {
                    let all = found.allSatisfy { $0.landmarks.count == 68 && $0.eyeLeft > 0 && $0.age >= 0 && $0.eyesInside != nil }
                    check("T-FACE-20", "landmarks, eyes, gender and age for every face (pose: \(FaceEngine.meanShape == nil ? "no mean shape" : "yes"))",
                          all && (FaceEngine.meanShape == nil || found.allSatisfy { $0.pose.count == 3 }))
                }
            }
        } else {
            report.add("SKIP T-FACE-11..13 engine: no models / picture given")
        }
        report.addSummary("App \(appVersion)")
        report.addSummary(failed == 0 ? "RESULT ALL PASSED" : "RESULT FAILURES PRESENT")
        report.addSummary("PASSED \(passed) FAILED \(failed)")
        return report.render()
    }

    /// --faceattrs MODELS PICTURE: every face with box, score, 5 points, landmarks' eyes, pose, check,
    /// gender, age and the vector (tools/faceref/attributes.py compares these with the face tool's code).
    static func attributesJSON(models: String, picture: String) -> String {
        guard let im = FacePixels.from(file: picture), let found = FaceEngine.shared.faces(in: im, models: models) else {
            return "ERROR " + FaceEngine.shared.lastError
        }
        let faces: [[String: Any]] = found.map { f in
            ["box": f.box.map { Double($0) }, "score": Double(f.score), "kps": f.points.map { $0.map { Double($0) } },
             "eye_left": Double(f.eyeLeft), "eye_right": Double(f.eyeRight), "pose": f.pose.map { Double($0) },
             "eyes_inside": f.eyesInside.map { $0 as Any } ?? NSNull(), "gender": f.gender, "age": f.age,
             "lmk68": f.landmarks.map { $0.map { Double($0) } }, "vector": f.vector.map { Double($0) }]
        }
        let doc: [String: Any] = ["size": [im.w, im.h], "meanshape": FaceEngine.meanShape != nil, "faces": faces]
        guard let d = try? JSONSerialization.data(withJSONObject: doc), let t = String(data: d, encoding: .utf8) else { return "ERROR json" }
        return t
    }
}
