// DLFormats.swift - Deliver plugin (alpha.60): the export formats ("presets") and what one drop will do.
// Seven formats come built in (the user's list, 2026-11-30); formats can be added, changed and removed.
// Settings (formats, output folder, chosen format) are saved by PhotoLab:
//   ~/Library/Application Support/PhotoLab Deliver/settings.json
// Foundation only (runs in the self-test anywhere).

import Foundation

typealias DJ = [String: Any]

struct DLFormat: Equatable {
    enum Kind: String { case dng, jpg, psd }
    var id: String
    var name: String
    var kind: Kind
    var suffix = ""
    // JPG / PSD
    var colorSpace = "AdobeRGB"        // sRGB / AdobeRGB / keep
    var quality = 12                   // JPG 0...12
    var bits = 8                       // 8 / 16 / 0 = keep
    var longSide = 0                   // 0 = full size; never enlarged
    var smartObject = false            // PSD: the raw embedded as a smart object
    var flatten = true                 // PSD
    var actionSet = ""                 // a Photoshop action played first (set + name)
    var actionName = ""
    var flattenOnConvert = false       // alpha.64: Convert to Profile with "Flatten Image to Preserve Appearance"
    var replaces = ""                  // alpha.64: a name ending this format replaces (PSD_Flat: "_Layer" -> "_Flat")
    // DNG (Adobe DNG Converter)
    var compatibility = "7.1"          // Camera Raw ... and later
    var preview = "full"               // none / medium / full
    var fastLoad = true

    var ext: String { return kind == .dng ? "dng" : kind.rawValue }

    static func dl(_ v: Any?) -> String {
        guard let v = v, !(v is NSNull) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return "\(v)"
    }
    static func int(_ v: Any?, _ d: Int) -> Int {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return i }
        return d
    }
    static func bool(_ v: Any?, _ d: Bool) -> Bool { return (v as? NSNumber)?.boolValue ?? d }

    init(id: String, name: String, kind: Kind) { self.id = id; self.name = name; self.kind = kind }

    init?(_ d: DJ) {
        guard let k = Kind(rawValue: DLFormat.dl(d["kind"])) else { return nil }
        let name = DLFormat.dl(d["name"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return nil }
        id = DLFormat.dl(d["id"]).isEmpty ? UUID().uuidString : DLFormat.dl(d["id"])
        self.name = name
        kind = k
        suffix = DLFormat.dl(d["suffix"])
        let cs = DLFormat.dl(d["colorSpace"])
        colorSpace = ["sRGB", "AdobeRGB", "keep"].contains(cs) ? cs : "AdobeRGB"
        quality = max(0, min(12, DLFormat.int(d["quality"], 12)))
        let b = DLFormat.int(d["bits"], 8)
        bits = [0, 8, 16].contains(b) ? b : 8
        longSide = max(0, min(30000, DLFormat.int(d["longSide"], 0)))
        smartObject = DLFormat.bool(d["smartObject"], false)
        flatten = DLFormat.bool(d["flatten"], true)
        actionSet = DLFormat.dl(d["actionSet"])
        actionName = DLFormat.dl(d["actionName"])
        let c = DLFormat.dl(d["compatibility"])
        compatibility = DLFormat.compatibilities.contains { $0.0 == c } ? c : "7.1"
        let pv = DLFormat.dl(d["preview"])
        preview = ["none", "medium", "full"].contains(pv) ? pv : "full"
        fastLoad = DLFormat.bool(d["fastLoad"], true)
        // Settings saved before alpha.64 have neither: the built-in format's value.
        let builtIn = DLFormat.builtIn.first { $0.id == id }
        flattenOnConvert = d["flattenOnConvert"] == nil ? (builtIn?.flattenOnConvert ?? false) : DLFormat.bool(d["flattenOnConvert"], false)
        replaces = d["replaces"] == nil ? (builtIn?.replaces ?? "") : DLFormat.dl(d["replaces"])
        if kind == .jpg { bits = 8; smartObject = false; flatten = true }
        if smartObject { flatten = false }
    }

    var dict: DJ {
        return ["id": id, "name": name, "kind": kind.rawValue, "suffix": suffix, "colorSpace": colorSpace, "quality": quality,
                "bits": bits, "longSide": longSide, "smartObject": smartObject, "flatten": flatten, "actionSet": actionSet,
                "actionName": actionName, "flattenOnConvert": flattenOnConvert, "replaces": replaces, "compatibility": compatibility, "preview": preview, "fastLoad": fastLoad]
    }

    /// (value, label): Adobe DNG Converter's -cr options.
    static let compatibilities: [(String, String)] = [("2.4", "Camera Raw 2.4 and later"), ("4.1", "Camera Raw 4.1 and later"),
        ("4.6", "Camera Raw 4.6 and later"), ("5.4", "Camera Raw 5.4 and later"), ("6.6", "Camera Raw 6.6 and later"),
        ("7.1", "Camera Raw 7.1 and later"), ("11.2", "Camera Raw 11.2 and later"), ("12.4", "Camera Raw 12.4 and later"),
        ("13.2", "Camera Raw 13.2 and later"), ("14.0", "Camera Raw 14.0 and later"), ("15.3", "Camera Raw 15.3 and later"),
        ("16.0", "Camera Raw 16.0 and later")]

    /// One line describing it (the format list).
    var summary: String {
        switch kind {
        case .dng:
            return "DNG \u{00B7} \(DLFormat.compatibilities.first { $0.0 == compatibility }?.1 ?? compatibility) \u{00B7} \(preview == "full" ? "full-size" : preview) preview\(fastLoad ? " \u{00B7} fast load data" : "")"
        case .jpg:
            return "JPG \u{00B7} \(colorSpace == "keep" ? "colour space kept" : (colorSpace == "sRGB" ? "sRGB" : "Adobe RGB"))\(flattenOnConvert && colorSpace != "keep" ? " (flatten to preserve appearance)" : "") \u{00B7} quality \(quality) \u{00B7} 8-bit \u{00B7} \(longSide > 0 ? "\(longSide) px long side" : "full size")"
        case .psd:
            var p = ["PSD", smartObject ? "raw as smart object" : (flatten ? "flattened" : "layers kept"),
                     colorSpace == "keep" ? "colour space kept" : (colorSpace == "sRGB" ? "sRGB" : "Adobe RGB"),
                     bits == 0 ? "bit depth kept" : "\(bits)-bit", longSide > 0 ? "\(longSide) px long side" : "full size"]
            if !actionName.isEmpty { p.insert("action \u{201C}\(actionName)\u{201D}", at: 1) }
            return p.joined(separator: " \u{00B7} ")
        }
    }

    /// The user's seven formats (2026-11-30).
    static var builtIn: [DLFormat] {
        var dng = DLFormat(id: "dng", name: "DNG", kind: .dng)
        dng.compatibility = "7.1"; dng.preview = "full"; dng.fastLoad = true
        var inet = DLFormat(id: "jpg-inet", name: "JPG_Inet", kind: .jpg)
        inet.colorSpace = "sRGB"; inet.quality = 12; inet.longSide = 3600; inet.suffix = "_Inet"; inet.flattenOnConvert = true
        var print = DLFormat(id: "jpg-print", name: "JPG_Print", kind: .jpg)
        print.colorSpace = "AdobeRGB"; print.quality = 12
        var light = DLFormat(id: "jpg-light", name: "JPG_Light", kind: .jpg)
        light.colorSpace = "AdobeRGB"; light.quality = 10; light.longSide = 3000
        var smart = DLFormat(id: "psd-smart", name: "PSD_Smart", kind: .psd)
        smart.colorSpace = "AdobeRGB"; smart.bits = 16; smart.smartObject = true; smart.flatten = false; smart.suffix = "_Layer"
        var flat = DLFormat(id: "psd-flat", name: "PSD_Flat", kind: .psd)
        flat.colorSpace = "AdobeRGB"; flat.bits = 16; flat.suffix = "_Flat"; flat.replaces = "_Layer"
        var cmyk = DLFormat(id: "psd-cmyk", name: "PSD_CMYK Flat", kind: .psd)
        cmyk.colorSpace = "keep"; cmyk.bits = 0; cmyk.suffix = "_CMYK_Flat"
        return [dng, inet, print, light, smart, flat, cmyk]
    }
}

/// Settings: formats, the chosen one, the output folder.
struct DLSettings {
    var formats: [DLFormat] = DLFormat.builtIn
    var current = "jpg-inet"
    var outputFolder = ""
    var photoshopApp = ""              // "" = the newest Photoshop (application id)

    static var dir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/PhotoLab Deliver")
    static var path: String { return (dir as NSString).appendingPathComponent("settings.json") }
    static var read: (String) -> Data? = { FileManager.default.contents(atPath: $0) }

    static func load() -> DLSettings {
        var s = DLSettings()
        guard let d = read(path), let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? DJ else { return s }
        if let fs = j["formats"] as? [DJ] {
            var seen = Set<String>()
            let list = fs.compactMap { DLFormat($0) }.filter { seen.insert($0.id).inserted }
            if !list.isEmpty { s.formats = list }
        }
        s.current = DLFormat.dl(j["current"])
        if !s.formats.contains(where: { $0.id == s.current }) { s.current = s.formats[0].id }
        s.outputFolder = DLFormat.dl(j["outputFolder"])
        s.photoshopApp = DLFormat.dl(j["photoshopApp"])
        return s
    }

    var json: String {
        let d: DJ = ["version": 1, "formats": formats.map { $0.dict }, "current": current, "outputFolder": outputFolder, "photoshopApp": photoshopApp]
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted]) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    var format: DLFormat { return formats.first { $0.id == current } ?? formats[0] }
}

/// What one drop does: which files, where each goes, which already exist.
struct DLPlan {
    struct Item {
        let source: String
        var target: String
        var clash: Bool            // a file of that name is already in the output folder
        var renamedInDrop: Bool    // two dropped pictures would have made the same name: this one gets " 2"
    }
    var items: [Item] = []
    var skipped: [(String, String)] = []     // (name, why)
    var skippedSources: [(String, String)] = []   // (source path, why): the queue marks these

    static let rawExtensions: Set<String> = ["nef", "nrw", "cr2", "cr3", "crw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "srw",
                                             "x3f", "3fr", "fff", "iiq", "erf", "mef", "mos", "dcr", "kdc", "rwl", "dng"]
    static let imageExtensions: Set<String> = rawExtensions.union(["jpg", "jpeg", "tif", "tiff", "psd", "psb", "png", "heic"])

    static func ext(_ p: String) -> String { return (p as NSString).pathExtension.lowercased() }
    static func base(_ p: String) -> String { return ((p as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// The name the output is built on: the picture's own, less the ending the format replaces
    /// ("Shot_Layer.psd" in PSD_Flat -> "Shot" + "_Flat"). Any case; never the whole name.
    static func outBase(_ p: String, _ f: DLFormat) -> String {
        let b = base(p), r = f.replaces
        if !r.isEmpty, b.count > r.count, b.lowercased().hasSuffix(r.lowercased()) { return String(b.dropLast(r.count)) }
        return b
    }

    /// The pictures in what was dropped: files as they are, folders one level deep; no hidden files or sidecars.
    static func pictures(_ paths: [String], isDir: (String) -> Bool, list: (String) -> [String]) -> [String] {
        var out: [String] = []
        for p in paths {
            if isDir(p) {
                for n in list(p).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where !n.hasPrefix(".") {
                    let f = (p as NSString).appendingPathComponent(n)
                    if !isDir(f) && imageExtensions.contains(ext(f)) { out.append(f) }
                }
            } else if !(p as NSString).lastPathComponent.hasPrefix(".") && imageExtensions.contains(ext(p)) {
                out.append(p)
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// "name 2.jpg", "name 3.jpg" ... (the Finder's Keep Both), avoiding `taken` (lower-case names).
    static func freeName(_ name: String, _ taken: Set<String>) -> String {
        let stem = (name as NSString).deletingPathExtension, e = (name as NSString).pathExtension
        var n = 2
        while true {
            let c = "\(stem) \(n)" + (e.isEmpty ? "" : "." + e)
            if !taken.contains(c.lowercased()) { return c }
            n += 1
        }
    }

    static func make(_ pictures: [String], format f: DLFormat, outDir: String, exists: (String) -> Bool) -> DLPlan {
        var plan = DLPlan()
        var taken = Set<String>()
        for src in pictures {
            let e = ext(src)
            if f.kind == .dng && (!rawExtensions.contains(e) || e == "dng") {
                let why = e == "dng" ? "already a DNG" : "not a camera raw file"
                plan.skipped.append(((src as NSString).lastPathComponent, why))
                plan.skippedSources.append((src, why))
                continue
            }
            var name = outBase(src, f) + f.suffix + "." + f.ext
            var renamed = false
            if taken.contains(name.lowercased()) {
                name = freeName(name, taken.union(Set([name.lowercased()])).union(existingNames(outDir, name, exists)))
                renamed = true
            }
            taken.insert(name.lowercased())
            let target = (outDir as NSString).appendingPathComponent(name)
            plan.items.append(Item(source: src, target: target, clash: !renamed && exists(target), renamedInDrop: renamed))
        }
        return plan
    }

    /// Names already in the folder that a free name must avoid ("name 2.jpg"...).
    static func existingNames(_ outDir: String, _ name: String, _ exists: (String) -> Bool) -> Set<String> {
        var s = Set<String>()
        let stem = (name as NSString).deletingPathExtension, e = (name as NSString).pathExtension
        for n in 2..<200 {
            let c = "\(stem) \(n)" + (e.isEmpty ? "" : "." + e)
            if exists((outDir as NSString).appendingPathComponent(c)) { s.insert(c.lowercased()) } else { break }
        }
        return s
    }

    /// Keep both: every clashing item gets a free name.
    mutating func keepBoth(exists: (String) -> Bool) {
        var taken = Set(items.map { ($0.target as NSString).lastPathComponent.lowercased() })
        for i in items.indices where items[i].clash {
            let dir = (items[i].target as NSString).deletingLastPathComponent, name = (items[i].target as NSString).lastPathComponent
            let free = DLPlan.freeName(name, taken.union(DLPlan.existingNames(dir, name, exists)))
            taken.insert(free.lowercased())
            items[i].target = (dir as NSString).appendingPathComponent(free)
            items[i].clash = false
        }
    }

    mutating func skipClashes() {
        for it in items where it.clash {
            skipped.append(((it.source as NSString).lastPathComponent, "already in the output folder"))
            skippedSources.append((it.source, "already in the output folder"))
        }
        items = items.filter { !$0.clash }
    }
}
