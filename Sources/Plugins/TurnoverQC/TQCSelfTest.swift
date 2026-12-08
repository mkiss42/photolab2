// TQCSelfTest.swift - Turnover QC plugin: `--selftest <job folder>` (CI, tools/build.sh makes the job).
// Only reads: the check is run on the made-up job and its results compared; the job must be unchanged.

import Foundation

enum TQCSelfTest {
    static func run() -> Int32 {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { print("FAIL T-TQC-0 no job folder given"); return 1 }
        let job = TQC.normPath(args[i + 1])
        var passed = 0, failed = 0
        func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1; print("PASS \(code) \(what)") } else { failed += 1; print("FAIL \(code) \(what) - \(detail)") }
        }
        func listing() -> [String] {
            var out: [String] = []
            if let e = FileManager.default.enumerator(atPath: job) { while let p = e.nextObject() as? String { out.append(p) } }
            return out.sorted()
        }
        let before = listing()
        let raws = TQC.join(job, TQCConfig.rawsFolder)
        let spell = TQCSpell(wordList: Bundle.main.path(forResource: "tqc-words", ofType: "txt"), customPath: "/nonexistent/none.txt")
        check("T-TQC-1", "word list bundled with the plugin", spell.wordCount > 100_000, "\(spell.wordCount) words")
        let r = TQCScanner.scan(job, settings: TQCSettings.defaults(), readExif: { _, _, _ in [:] }, spell: spell)
        let keys = Set((r?.allIssues ?? []).map { $0.key })
        check("T-TQC-2", "scan: placeholders, Supp Cat capitalisation, unmatched JPG, missing sidecar, illegal names, spelling",
              keys.contains("fill:Description/Caption") && keys.contains("suppcat:1:event") && keys.contains("orphan:all")
                && keys.contains("sidecar:all") && keys.contains("name:all") && keys.contains("typo:arrivd"),
              keys.sorted().joined(separator: ","))
        check("T-TQC-3", "the job folder is found from a picture inside it",
              TQCScanner.jobRoot(for: TQC.join(raws, "DSC_0001.NEF")) == job)
        let sugg = spell.suggestions("arrivd")
        check("T-TQC-4", "spelling suggestions", sugg.contains("arrived"), sugg.joined(separator: ","))
        let rules = TQCSettings.defaults()["supp_cat_1"] as? [String: Any] ?? [:]
        check("T-TQC-5", "Supp Cat rules: capitalisation, a missing year, a near miss",
              TQCSuppCat.validate("event", rules: rules)?.suggestions.first == "Event"
                && TQCSuppCat.validate("New Years", rules: rules)?.text.contains("missing the year") == true
                && TQCSuppCat.validate("Feture", rules: rules)?.suggestions.first == "Feature"
                && TQCSuppCat.validate("Event", rules: rules) == nil)
        let word = TQC.replaceWord(in: "guests arrivd, arrivdx; Arrivd", old: "arrivd", new: "arrived") as? String
        check("T-TQC-6", "fixes: whole-word replace; Supp Cat insert moves the others down",
              word == "guests arrived, arrivdx; Arrivd"
                && TQC.suppCatsAfterFix(["Gala", "Night"], position: 1, value: "Event", insert: true) == ["Event", "Gala", "Night"]
                && TQC.suppCatsAfterFix(["", "Gala"], position: 1, value: "Event", insert: false) == ["Event", "Gala"],
              word ?? "-")
        if let res = r {
            let p1 = TQC.join(raws, "DSC_0001.NEF"), p3 = TQC.join(raws, "DSC_0003.NEF"), orphan = TQC.join(raws, "DSC_0009.JPG")
            let rem = TQCArchivePlan.removals(res, verified: [p1], noSidecar: [p3], deleteOrphans: [orphan], exists: { FileManager.default.fileExists(atPath: $0) })
            check("T-TQC-7", "Prepare for Archive plan: a sidecar goes only when its raw passed; its camera JPG too; chosen unmatched JPGs",
                  rem.sidecars == [TQC.join(raws, "DSC_0001.xmp")] && rem.keptSidecars == [TQC.join(raws, "DSC_0002.xmp")]
                    && rem.jpgs == [TQC.join(raws, "DSC_0001.JPG")] && rem.orphans == [orphan],
                  "\(rem.sidecars.count) \(rem.keptSidecars.count) \(rem.jpgs.count) \(rem.orphans.count)")
        } else {
            check("T-TQC-7", "Prepare for Archive plan", false, "no scan")
        }
        TQCPaperworkSelfTest.run(job: job, check: check)
        // alpha.131: a raw and its camera JPG out of step - the newest wins (the metadata dates, else the file dates).
        let d1 = TQCScanner.metaDate("2026-11-27T10:30:00+01:00"), d2 = TQCScanner.metaDate("2026:11:27 09:30:00Z")
        let d3 = TQCScanner.metaDate("2026:11:27 09:31:00Z")
        check("T-TQC-9", "out of step: metadata dates in both forms; the newer side wins, ties to the raw; file dates when a side has none",
              d1 != nil && d1 == d2 && TQCScanner.isNewer(d3, 0, than: d1, 100) && TQCScanner.isNewer(d1, 0, than: d2, 100)
                && !TQCScanner.isNewer(d1, 0, than: d3, 0) && TQCScanner.isNewer(nil, 200, than: d3, 100) && TQCScanner.metaDate("") == nil,
              "\(String(describing: d1)) \(String(describing: d2))")
        check("T-TQC-8", "nothing in the job changed (the plugin only reads)", listing() == before)
        print("PASSED \(passed) FAILED \(failed)")
        return failed == 0 ? 0 : 1
    }
}
