// IBStore.swift - InstaBinder: its own settings and presets (saved through PhotoLab: host.sharedText.write;
// carried by Export PhotoLab Data), the fonts it can draw, and which InDesign this Mac has.

import AppKit
import CoreText

final class IBStore {
    static let shared = IBStore()
    static let dir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/PhotoLab InstaBinder")
    static var settingsPath: String { return (dir as NSString).appendingPathComponent("settings.json") }
    static var presetsPath: String { return (dir as NSString).appendingPathComponent("presets.json") }

    var thumb: CGFloat = 320
    var outsThumb: CGFloat = 160
    /// New binders start with these (a preset made the default).
    var defaults = IBSettings()
    /// Name -> settings.
    var presets: [String: IBSettings] = [:]
    /// InDesign's PDF presets as it last listed them on THIS Mac (empty: not asked yet). alpha.165 (user): PDF presets
    /// are a Mac's own - InDesign can't use another Mac's (an engine error) - so a list brought from another Mac with
    /// Export PhotoLab Data is not used (`pdfPresetsMac` says whose it is); that Mac's .joboptions files can be
    /// imported with it instead (PhotoLab Data's "PDF presets").
    var pdfPresets: [String] = []

    /// This Mac's hardware id (gethostuuid), to know whose PDF preset list settings.json holds.
    static let macID: String = {
        var u = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&u, &wait) == 0 else { return Host.current().localizedName ?? "" }
        return u.map { String(format: "%02x", $0) }.joined()
    }()

    /// Is this preset on this Mac (InDesign's list, or before it was asked, its own and the .joboptions found)?
    func pdfPresetHere(_ name: String) -> Bool { return knownPDFPresets.contains(name) }
    /// The InDesign to use (its .app path; "" = the newest on this Mac).
    var indesignPath = ""
    /// alpha.115: Stay on top (footer), the tools' open sections, words learned by the spelling checker.
    var stayOnTop = false
    /// alpha.133: how long InDesign takes per page on this Mac (learned from exports; the progress bar's estimate).
    var secondsPerPage: Double = 2.5
    /// alpha.133: the last Live Binder folders and wait (offered for a binder without its own).
    var liveDefaults: [String: Any] = [:]
    /// alpha.136: what was ticked last when a Live Binder closed: Combined PDF, View PDF, InDesign, IDML.
    var liveCloseOutputs: [Bool] = [true, false, false, false]
    var openSections: [String: Bool] = [:]
    var learnedWords: [String] = []
    /// alpha.117: the last highlight (text, colour) and the Placeholders and Markers box (text, colour, vertical).
    var highlightText = ""
    var highlightColor = "red"
    var markText = ""
    var markColor = "yellow"
    var markVertical = false

    /// InDesign's own presets, always there.
    static let builtInPDFPresets = ["[High Quality Print]", "[PDF/X-1a:2001]", "[PDF/X-3:2002]", "[PDF/X-4:2008]", "[Press Quality]", "[Smallest File Size]"]

    /// The presets for the menus: InDesign's list once known; before that its own presets and the shared Adobe
    /// PDF settings files (.joboptions) found on this Mac.
    var knownPDFPresets: [String] {
        if !pdfPresets.isEmpty { return pdfPresets }
        var out = IBStore.builtInPDFPresets
        let dirs = [(NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Adobe/Adobe PDF/Settings"),
                    "/Library/Application Support/Adobe/Adobe PDF/Settings"]
        for d in dirs {
            for n in ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).sorted() where n.lowercased().hasSuffix(".joboptions") {
                let name = (n as NSString).deletingPathExtension
                if !out.contains(name) { out.append(name) }
            }
        }
        return out
    }
    private let saveQueue = DispatchQueue(label: "instabinder.settings")

    var presetNames: [String] { return presets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func load() {
        if let d = FileManager.default.contents(atPath: IBStore.settingsPath),
            let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] {
            if let v = ibNumber(j["thumb"]), v >= 120, v <= 800 { thumb = v }
            if let v = ibNumber(j["outsThumb"]), v >= 60, v <= 400 { outsThumb = v }
            if let s = j["defaults"] as? [String: Any] { defaults = IBSettings(json: s) }
            pdfPresets = j["pdfPresets"] as? [String] ?? []
            // alpha.165: a list made on another Mac (brought by Import PhotoLab Data) is not this Mac's
            if let mac = j["pdfPresetsMac"] as? String, mac != IBStore.macID { pdfPresets = [] }
            if j["pdfPresetsMac"] == nil { pdfPresets = [] }        // before alpha.165: can't tell whose; asked again
            indesignPath = j["indesign"] as? String ?? ""
            stayOnTop = ibBool(j["stayOnTop"], false)
            for (k, v) in j["sections"] as? [String: Any] ?? [:] { openSections[k] = ibBool(v, false) }
            learnedWords = j["learnedWords"] as? [String] ?? []
            highlightText = j["highlightText"] as? String ?? ""
            highlightColor = j["highlightColor"] as? String ?? "red"
            markText = j["markText"] as? String ?? ""
            markColor = j["markColor"] as? String ?? "yellow"
            markVertical = ibBool(j["markVertical"], false)
            if let v = (j["secondsPerPage"] as? NSNumber)?.doubleValue, v > 0.1, v < 600 { secondsPerPage = v }
            liveDefaults = j["live"] as? [String: Any] ?? [:]
            if let a = j["liveClose"] as? [Bool], a.count == 4 { liveCloseOutputs = a }
        }
        if let d = FileManager.default.contents(atPath: IBStore.presetsPath),
            let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] {
            for (k, v) in j { if let s = v as? [String: Any] { presets[k] = IBSettings(json: s) } }
        }
    }

    private func write(_ obj: [String: Any], to path: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
            let text = String(data: d, encoding: .utf8) else { return }
        saveQueue.async {
            let r = PluginKit.shared.callAndWait("host.sharedText.write", ["path": path, "text": text], timeout: 30)
            if let m = r.message { PluginKit.shared.log("W-IB-2 InstaBinder settings not saved: \(m)", warn: true) }
        }
    }

    func saveSettings() {
        write(["thumb": Double(thumb), "outsThumb": Double(outsThumb), "defaults": defaults.json, "pdfPresets": pdfPresets,
               "pdfPresetsMac": IBStore.macID,
               "indesign": indesignPath, "stayOnTop": stayOnTop, "sections": openSections, "learnedWords": learnedWords,
               "highlightText": highlightText, "highlightColor": highlightColor, "markText": markText, "markColor": markColor,
               "markVertical": markVertical, "secondsPerPage": secondsPerPage, "live": liveDefaults, "liveClose": liveCloseOutputs], to: IBStore.settingsPath)
    }

    /// One InDesign document of `pages` pages took `seconds`: the estimate moves a third of the way towards it.
    func learnPace(_ seconds: Double, pages: Int) {
        guard pages > 0, seconds > 0.5 else { return }
        let one = min(600, seconds / Double(pages))
        secondsPerPage = secondsPerPage * 0.67 + one * 0.33
        saveSettings()
    }

    func savePresets() {
        var j: [String: Any] = [:]
        for (k, v) in presets { j[k] = v.json }
        write(j, to: IBStore.presetsPath)
    }
}

// MARK: - Fonts

enum IBFonts {
    /// Adobe's own fonts (Minion Pro comes with Adobe's apps) are not always active for other programs:
    /// they are registered for this program only, so the grid draws captions in the fonts InDesign uses.
    /// Local folders only (never a share). Off the main thread.
    static func registerAdobeFonts() {
        let fm = FileManager.default
        var dirs = ["/Library/Application Support/Adobe/Fonts",
                    (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Adobe/Fonts")]
        for app in (try? fm.contentsOfDirectory(atPath: "/Applications")) ?? [] where app.hasPrefix("Adobe InDesign") {
            dirs.append("/Applications/\(app)/Fonts")
        }
        let exts: Set<String> = ["otf", "ttf", "ttc", "dfont", "otc"]
        var count = 0
        for d in dirs {
            guard let e = fm.enumerator(atPath: d) else { continue }
            while let rel = e.nextObject() as? String {
                guard exts.contains((rel as NSString).pathExtension.lowercased()) else { continue }
                let url = URL(fileURLWithPath: (d as NSString).appendingPathComponent(rel)) as CFURL
                if CTFontManagerRegisterFontsForURL(url, .process, nil) { count += 1 }
            }
        }
        if count > 0 { PluginKit.shared.log("InstaBinder: \(count) Adobe font file(s) made available for drawing captions") }
    }

    static var families: [String] {
        return NSFontManager.shared.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func has(_ family: String) -> Bool {
        return NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
    }

    private static var cache: [String: NSFont] = [:]

    /// The font for a caption (main thread; remembered).
    static func font(_ family: String, _ style: IBStyle, _ size: CGFloat) -> NSFont {
        let key = "\(family)|\(style.rawValue)|\(size)"
        if let f = cache[key] { return f }
        let f = makeFont(family, style, size)
        if cache.count > 3000 { cache.removeAll() }
        cache[key] = f
        return f
    }

    /// Forgets remembered fonts (after Adobe's fonts were made available).
    static func forget() { cache.removeAll() }

    private static func makeFont(_ family: String, _ style: IBStyle, _ size: CGFloat) -> NSFont {
        var traits: NSFontTraitMask = []
        if style.bold { traits.insert(.boldFontMask) }
        if style.italic { traits.insert(.italicFontMask) }
        let fm = NSFontManager.shared
        if let f = fm.font(withFamily: family, traits: traits, weight: 5, size: size) { return f }
        if let f = fm.font(withFamily: "Times", traits: traits, weight: 5, size: size) { return f }
        return NSFont.systemFont(ofSize: size)
    }
}

// MARK: - InDesign on this Mac (export needs it; arranging does not)

enum IBInDesign {
    struct Copy { let path: String; let version: String; let major: Int }

    /// Every InDesign Launch Services knows of, newest first.
    static func installed() -> [Copy] {
        var out: [Copy] = []
        var seen = Set<String>()
        var urls: [URL] = []
        if let a = LSCopyApplicationURLsForBundleIdentifier("com.adobe.InDesign" as CFString, nil)?.takeRetainedValue() as? [URL] { urls += a }
        for app in (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? [] where app.hasPrefix("Adobe InDesign") {
            let inner = "/Applications/\(app)/\(app).app"
            if FileManager.default.fileExists(atPath: inner) { urls.append(URL(fileURLWithPath: inner)) }
        }
        for u in urls {
            let p = u.path
            if !seen.insert(p).inserted { continue }
            guard let b = Bundle(path: p), (b.bundleIdentifier ?? "").lowercased() == "com.adobe.indesign" else { continue }
            let v = b.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
            let major = Int(v.split(separator: ".").first ?? "") ?? 0
            out.append(Copy(path: p, version: v, major: major))
        }
        return out.sorted { $0.major > $1.major }
    }

    /// "2020" for version 15 (InDesign CC 2018 is 13).
    static func year(_ major: Int) -> String {
        return major >= 13 ? String(2005 + major) : "CS\(major - 2)"
    }

    static func summary(_ copies: [Copy]) -> String {
        guard let n = copies.first else {
            return "InDesign is not on this Mac: binders can be arranged here; exporting needs InDesign."
        }
        let more = copies.count > 1 ? " (+\(copies.count - 1) older)" : ""
        return "InDesign \(year(n.major)) (\(n.version))\(more)"
    }
}
