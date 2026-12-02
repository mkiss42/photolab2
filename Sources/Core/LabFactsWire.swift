// LabFactsWire.swift  (PhotoLab P21: picture details from the host Mac)
// PhotoFacts as plain JSON values for the lab network ("facts.get"). Only what a contact sheet
// shows; nothing else about the file travels.

import Foundation

extension PhotoFacts {
    var labDict: [String: Any] {
        var d: [String: Any] = ["w": width, "h": height]
        if let v = rating { d["r"] = v }
        if let v = colorClass { d["c"] = v }
        if let v = label { d["l"] = v }
        if let v = camera { d["cam"] = v }
        if let v = lens { d["lens"] = v }
        if let v = iso { d["iso"] = v }
        if let v = fNumber { d["f"] = v }
        if let v = exposure { d["x"] = v }
        if let v = dateTaken { d["dt"] = v }
        if let v = metadataDate { d["md"] = v }
        if let v = ratingSource { d["rs"] = v }
        return d
    }

    init?(labDict d: [String: Any]) {
        guard let w = (d["w"] as? NSNumber)?.intValue, let h = (d["h"] as? NSNumber)?.intValue else { return nil }
        self.init()
        width = w
        height = h
        rating = (d["r"] as? NSNumber)?.intValue
        colorClass = (d["c"] as? NSNumber)?.intValue
        label = d["l"] as? String
        camera = d["cam"] as? String
        lens = d["lens"] as? String
        iso = (d["iso"] as? NSNumber)?.intValue
        fNumber = (d["f"] as? NSNumber)?.doubleValue
        exposure = (d["x"] as? NSNumber)?.doubleValue
        dateTaken = d["dt"] as? String
        metadataDate = (d["md"] as? NSNumber)?.doubleValue
        ratingSource = d["rs"] as? String
        if let r = rating, r < -1 || r > 5 { rating = nil }
        if let c = colorClass, c < 0 || c > 8 { colorClass = nil }
    }
}

/// alpha.79: details another Mac holds in memory count only for the same sidecar state: both without
/// one (< 0), or both with the same date (within SMB's 2 ms rounding).
enum LabFactsStamp {
    static func sidecarMatches(_ here: Double, _ there: Double) -> Bool {
        if here < 0 || there < 0 { return here < 0 && there < 0 }
        return abs(here - there) <= 0.002
    }
}
