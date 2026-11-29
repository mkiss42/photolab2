// FaceSelfTest.swift  (PhotoLab P22)
// --facetest [MODELS PICTURE] - the face database always (made-up vectors); the engine too when
// CI (or anyone) gives the buffalo_l folder and InsightFace's group test picture (6 faces).

import Foundation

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
            }
        } else {
            report.add("SKIP T-FACE-11..13 engine: no models / picture given")
        }
        report.addSummary("App \(appVersion)")
        report.addSummary(failed == 0 ? "RESULT ALL PASSED" : "RESULT FAILURES PRESENT")
        report.addSummary("PASSED \(passed) FAILED \(failed)")
        return report.render()
    }
}
