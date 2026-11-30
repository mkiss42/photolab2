// TQCPaperworkSelfTest.swift - Turnover QC plugin (alpha.59): checks of the Paperwork logic, run by
// --selftest (T-TQC-9..13). Foundation only; reads the made-up job, changes nothing.

import Foundation

enum TQCPaperworkSelfTest {
    static func run(job: String, check: (String, String, Bool, String) -> Void) {
        let conf = TQCSettings.defaults()
        let (n, _) = TQCPaperwork.buildNames(cat1: "event", cat2: "Gala", cat3: "", year: "2026", month: "01", day: "02", conf: conf)
        let (_, bad) = TQCPaperwork.buildNames(cat1: "Nonsense", cat2: "Gala", cat3: "", year: "2026", month: "01", day: "02", conf: conf)
        check("T-TQC-9", "paperwork naming: collection, Asset path, dateShot; a category that isn't accepted",
              n?["collection_name"] == "20260102_Event_Gala" && n?["asset_path"] == "Photo Repository/01 Events/2026/20260102_Event_Gala.collection"
                && n?["date_shot"] == "01/02/2026" && n?["org_cont"] == "ORG" && (bad ?? "").contains("not an accepted category"),
              "\(n ?? [:]) | \(bad ?? "-")")
        let sel = TQC.join(job, TQCConfig.selectsFolder)
        let (roots, err) = TQCPaperwork.selectsScope([job])
        let found = TQCPaperwork.findImages(roots ?? [])
        check("T-TQC-10", "02 Selects found inside the job; its pictures listed",
              TQCPaperwork.isSelects("02 Selects") && TQCPaperwork.isSelects("02_selects") && TQCPaperwork.isSelects("Selects")
                && !TQCPaperwork.isSelects("Selects old") && roots == [sel] && found.images.count == 1 && TQCPaperwork.pickSource(found.images) != nil,
              "\(roots ?? []) \(err ?? "") \(found.images.count)")
        let tv = TQCPaperwork.templateValues(["collection_name": "C", "date_shot": "D", "asset_path": "Root/Events/2026/C.collection", "creator_name": "P"])
        check("T-TQC-11", "the forms' values; the Alert form's line break after the last slash; safe file names",
              tv["Alert.pdf"]?["alert_directory"] == "Root/Events/2026/\nC.collection" && tv["Turnover.pdf"]?["turnover_name"] == "P"
                && TQCPaperwork.safeFilename("a/b:c*d") == "a-b-c-d", "")
        let x1 = "<x:xmpmeta><rdf:Description xmp:Rating=\"3\"/></x:xmpmeta>", x2 = "<xmp:Rating> 5 </xmp:Rating>"
        check("T-TQC-12", "star ratings in XMP (attribute and element)",
              TQCPaperwork.rating(x1) == 3 && TQCPaperwork.rating(x2) == 5 && TQCPaperwork.rating("<x/>") == nil, "")
        let meta: [String: Any] = ["XMP-photoshop:SupplementalCategories": ["Event", "Gala", "Night"], "XMP-iptcCore:Location": "Main Hall",
                                   "XMP-dc:Creator": ["A. Person", "B. Person"], "ExifIFD:DateTimeOriginal": "2026:03:04 10:00:00"]
        let (j, _) = TQCPaperwork.buildJob(meta, count: 12, source: "x.jpg", conf: conf)
        var noLoc = meta
        noLoc.removeValue(forKey: "XMP-iptcCore:Location")
        let (_, e2) = TQCPaperwork.buildJob(noLoc, count: 1, source: "x.jpg", conf: conf)
        check("T-TQC-13", "the ten fields from one picture's metadata; a missing field named",
              TQC.str(j?["collection_name"]) == "20260304_Event_Gala_Night" && TQC.str(j?["description"]) == "Night"
                && TQC.str(j?["creator_name"]) == "A. Person, B. Person" && TQC.str(j?["specific_location"]) == "Main Hall"
                && (e2 ?? "").contains("Location (Sublocation)"),
              "\(j ?? [:]) | \(e2 ?? "-")")
    }
}
