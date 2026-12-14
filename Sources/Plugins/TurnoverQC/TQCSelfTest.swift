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
        // alpha.147: the guided workflow's platform-independent parts (TurnoverFlow.swift, FRRoute.swift).
        let fl: [String: [String]] = ["/J": ["01 Raw", "02 Selects", ".DS_Store"], "/J/02 Selects": ["a.NEF", "a.xmp", "sub", ".x"],
                                      "/J/02 Selects/sub": ["b.jpg"], "/K": ["01 Raw"], "/E": ["02 Selects"], "/E/02 Selects": ["sub"]]
        let fd: Set<String> = ["/J/01 Raw", "/J/02 Selects", "/J/02 Selects/sub", "/K/01 Raw", "/E/02 Selects", "/E/02 Selects/sub"]
        func src(_ r: String, _ sc: TQCTransferScope) -> [String]? { return TQCFlow.sources(r, scope: sc, list: { fl[$0] ?? [] }, isDir: { fd.contains($0) }).0 }
        check("T-TQC-20", "turnover sources: 02 Selects' files only (no subfolders, no hidden), with subfolders, the whole job; none without files",
              src("/J", .selectsFiles) == ["/J/02 Selects/a.NEF", "/J/02 Selects/a.xmp"] && src("/J", .selectsAll) == ["/J/02 Selects"]
                && src("/J", .wholeJob) == ["/J"] && src("/K", .selectsFiles) == nil && src("/E", .selectsFiles) == nil
                && TQCTransferScope(rawValue: TQCTransferScope.selectsFiles.rawValue) == .selectsFiles,
              "\(String(describing: src("/J", .selectsFiles)))")
        check("T-TQC-21", "archived job folder name: _LTO added once",
              TQCFlow.ltoName("Job 1") == "Job 1_LTO" && TQCFlow.ltoName("Job 1_LTO") == "Job 1_LTO")
        let link = TQCFlow.basicsLink("http://127.0.0.1:8770/", name: "Gala & Co #1", points: 42, package: true, stamp: "17")
        var back: [String: Any]?
        if let r = link.range(of: "#plprefill="), let raw = String(link[r.upperBound...]).removingPercentEncoding,
           let d = raw.data(using: .utf8) { back = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
        check("T-TQC-22", "Basics Dashboard link: address kept, name/points/package round-trip, nothing unescaped",
              link.hasPrefix("http://127.0.0.1:8770/?pl=17#plprefill=") && TQC.str(back?["name"]) == "Gala & Co #1" && TQC.str(back?["points"]) == "42"
                && (back?["package"] as? Bool) == true && !link.contains(" ") && !link.contains("&")
                && TQCFlow.validAddress("http://127.0.0.1:8770") && !TQCFlow.validAddress("ftp://x") && TQCFlow.basicsBase("http://h:1/#x") == "http://h:1"
                && TQCFlow.points(["three_star_count": 7]) == 7 && TQCFlow.jobName(nil, root: "/V/Job") == "Job",
              link)
        let fjs = TQCFlow.basicsFillJS(name: "Gala \"#1\" \u{2028}", points: 7, package: false)
        var fobj: [String: Any]?
        if let a = fjs.range(of: "})(", options: .backwards), fjs.hasSuffix(")"),
           let d = String(fjs[a.upperBound..<fjs.index(before: fjs.endIndex)]).data(using: .utf8) {
            fobj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        }
        check("T-TQC-24", "Basics Dashboard fill script: the values go in as a JSON literal (quotes, line separators safe); every answer has a message",
              TQC.str(fobj?["name"]) == "Gala \"#1\" \u{2028}" && TQC.str(fobj?["points"]) == "7" && (fobj?["pkg"] as? Bool) == false
                && !fjs.contains("\u{2028}") && ["filled", "norole", "nofields", "jsoff", "nochrome", "error"].allSatisfy { !TQCFlow.basicsMessage($0, package: true).isEmpty },
              fjs.count > 0 ? "" : "empty")
        check("T-TQC-29", "alpha.170: no 3-star select is flagged (blocking); one is enough; no JPG/DNG selects: nothing to say; Contact Web URLs and World Region not checked",
              TQCScanner.threeStarIssue(rateable: 4, threeStars: 0)?.blocking == true && TQCScanner.threeStarIssue(rateable: 4, threeStars: 1) == nil
                && TQCScanner.threeStarIssue(rateable: 0, threeStars: 0) == nil
                && !TQCConfig.fields.contains { $0.label == "Contact Web URLs" } && !TQCConfig.locationMembers.contains { $0.member == "WorldRegion" }, "")
        check("T-TQC-25", "Basics address as copied: scheme added when missing, \"#...\" dropped, other schemes and spaces refused",
              TQCFlow.normalizedAddress(" 127.0.0.1:8770/ ") == "http://127.0.0.1:8770/" && TQCFlow.normalizedAddress("http://h.local:8770/#x") == "http://h.local:8770/"
                && TQCFlow.normalizedAddress("ftp://h") == nil && TQCFlow.normalizedAddress("a b") == nil && TQCFlow.normalizedAddress("") == nil
                && TQCFlow.basicsFillJS(name: "x", points: 1, package: false).contains("el('app')")
                && !TQCFlow.basicsFillJS(name: "x", points: 1, package: false).contains("currentRole"))
        let sl: [String: [String]] = ["/J": ["02 Selects"], "/J/02 Selects": ["b.jpg", "Sub 10", "Sub 2", ".DS_Store"],
                                      "/J/02 Selects/Sub 2": ["x.jpg", "Deep"], "/J/02 Selects/Sub 2/Deep": ["y.jpg", ".h"], "/J/02 Selects/Sub 10": ["z.jpg"]]
        let sd: Set<String> = ["/J/02 Selects", "/J/02 Selects/Sub 2", "/J/02 Selects/Sub 10", "/J/02 Selects/Sub 2/Deep"]
        let scs = TQCFlow.selectsContents("/J", list: { sl[$0] ?? [] }, isDir: { sd.contains($0) })
        let one = scs.map { TQCFlow.elvisDrop($0, loose: true, subs: ["/J/02 Selects/Sub 2"]) }
        let two = scs.map { TQCFlow.elvisDrop($0, loose: false, subs: ["/J/02 Selects/Sub 2", "/J/02 Selects/Sub 10"]) }
        check("T-TQC-26", "Route to Elvis: 02 Selects' loose files and subfolders (natural order, files counted at any depth, hidden skipped); "
              + "sub-collections only when two or more subfolders are ticked",
              scs?.loose == ["/J/02 Selects/b.jpg"] && (scs?.subs.map { "\($0.name):\($0.files)" } ?? []) == ["Sub 2:2", "Sub 10:1"]
                && one?.paths == ["/J/02 Selects/b.jpg", "/J/02 Selects/Sub 2"] && one?.subCollections.isEmpty == true
                && two?.paths == ["/J/02 Selects/Sub 2", "/J/02 Selects/Sub 10"] && (two?.subCollections.map { TQC.str($0["name"]) } ?? []) == ["Sub 2", "Sub 10"]
                && TQCFlow.selectsContents("/K", list: { _ in [] }, isDir: { _ in false }) == nil)
        let zs: J = ["zones": [["id": "z1", "name": "Elvis Turnover"], ["id": "z2", "name": " Archive "]]]
        check("T-TQC-23", "File Router zones found by name (any case, spaces ignored); a missing one is nil",
              FRRoute.zoneID(named: "elvis turnover", in: zs) == "z1" && FRRoute.zoneID(named: "ARCHIVE", in: zs) == "z2"
                && FRRoute.zoneID(named: "Other", in: zs) == nil && FRRoute.zoneNames(zs) == ["Elvis Turnover", " Archive "])
        check("T-TQC-8", "nothing in the job changed (the plugin only reads)", listing() == before)
        print("PASSED \(passed) FAILED \(failed)")
        return failed == 0 ? 0 : 1
    }
}
