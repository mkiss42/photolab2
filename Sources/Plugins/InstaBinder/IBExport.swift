// IBExport.swift - InstaBinder release 2: export through InDesign (docs/INSTABINDER.md section 6).
// Names (the File Name, _View, a page's shots, _R / _RA revisions so nothing is written over), the job each
// InDesign document is made from (every frame worked out here, from the one geometry), and the run over the
// documents of an export. Foundation + CoreGraphics only: the self-test runs it with a stand-in InDesign.

import Foundation
import CoreGraphics

/// What the export talks to: InDesign (through osascript) and the file system (reading only).
protocol IBInDesignEnv: AnyObject {
    /// Runs the engine script with `job`; the script's result, or why there is none.
    func run(_ job: [String: Any], timeout: Double) -> (result: [String: Any]?, error: String?)
    func exists(_ path: String) -> Bool
}

struct IBOutputs: Equatable {
    var indd = true, idml = true, pdf = true, view = true
    /// alpha.166: the IDML into this folder instead (Live Binder: its pages' IDMLs, hidden beside their PDFs).
    var idmlFolder: String?
    var any: Bool { return indd || idml || pdf || view }
    init(_ s: IBSettings) { indd = s.makeIndd; idml = s.makeIdml; pdf = s.makePdf; view = s.makeView }
    init() {}
}

/// One InDesign document of an export: its name (before a revision is added) and its pages.
struct IBExportSet {
    var base: String
    var pages: [IBPage]
}

struct IBExportReport {
    var made: [String] = []
    var failed: [(name: String, why: String)] = []
    var notes: [String] = []
    var stopped = false
}

enum IBExport {
    static let outputEndings = [".indd", ".idml", ".pdf", "_View.pdf"]
    /// The custom layouts' folder (IBLayoutLibrary): <id>.idml, .jpg, .json, written by InDesign.
    static var layoutsFolder: String {
        return (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/PhotoLab InstaBinder/Layouts")
    }

    /// A typed or chosen name without the endings InstaBinder adds (".pdf", "_View.pdf"...).
    static func cleanName(_ typed: String) -> String {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for e in ["_view.pdf", ".indd", ".idml", ".pdf", ".instabinder"] where s.lowercased().hasSuffix(e) {
            s = String(s.dropLast(e.count))
            break
        }
        return IBNames.safeFileName(s)
    }

    /// A page's shots for the name of its own files: "DSC1234", or "DSC1234-DSC1240" for several pictures.
    static func shotsName(_ page: IBPage) -> String {
        let s = page.images.filter { !IBPlaceholder.isPlaceholder($0) }.map { IBNames.shot(IBNames.base($0)) }.filter { !$0.isEmpty }.joined(separator: "-")
        if s.isEmpty, let ref = page.customRef { return IBNames.safeFileName(ref.name) }
        if s.isEmpty, let ph = page.images.first.flatMap(IBPlaceholder.from) { return IBNames.safeFileName(ph.text.isEmpty ? "Placeholder" : String(ph.text.prefix(40))) }
        return s
    }

    /// Page numbers for a combined export's name: "p1-p8"; gaps: "p1-p3_p7"; one page: "p5".
    static func pageRangeName(_ numbers: [Int]) -> String {
        let ns = Array(Set(numbers.filter { $0 > 0 })).sorted()
        guard var start = ns.first else { return "" }
        var parts: [String] = []
        var prev = start
        for n in ns.dropFirst() + [Int.max] {
            if n == prev + 1 { prev = n; continue }
            parts.append(start == prev ? "p\(start)" : "p\(start)-p\(prev)")
            start = n
            prev = n
        }
        return parts.joined(separator: "_")
    }

    /// The files of a set: indd, idml, pdf, view (nil where not made).
    static func paths(_ base: String, folder: String, _ o: IBOutputs) -> (indd: String?, idml: String?, pdf: String?, view: String?) {
        func p(_ ending: String) -> String { return (folder as NSString).appendingPathComponent(base + ending) }
        let idml = o.idmlFolder.map { ($0 as NSString).appendingPathComponent(base + ".idml") } ?? p(".idml")
        return (o.indd ? p(".indd") : nil, o.idml ? idml : nil, o.pdf ? p(".pdf") : nil, o.view ? p("_View.pdf") : nil)
    }

    /// `base` or its first revision (_R, _RA ...) for which no file of the set exists (BinderDrop's rule).
    static func freeBase(_ base: String, folder: String, exists: (String) -> Bool) -> String {
        var n = 0
        while n < 2000 {
            let b = base + IBNames.revSuffix(n)
            let taken = outputEndings.contains { exists((folder as NSString).appendingPathComponent(b + $0)) }
            if !taken { return b }
            n += 1
        }
        return base + "_" + ibNewID()
    }

    /// The caption as InDesign gets it: paragraphs (alignment) of runs (text, family, style, size). The global
    /// caption is centred (each of its lines a paragraph); the custom caption is its own paragraph(s) with its
    /// alignment, or is appended to the global caption's last line.
    static func captionParagraphs(global: String, custom: String, page: IBPage, settings s: IBSettings) -> [[String: Any]] {
        func run(_ t: String, _ style: IBStyle) -> [String: Any] {
            return ["text": t, "family": s.fontFamily, "style": style.rawValue, "size": Double(s.fontSize)]
        }
        var paras: [(align: String, runs: [[String: Any]])] = []
        if !global.isEmpty {
            for line in global.components(separatedBy: "\n") { paras.append(("center", [run(line, s.fontStyle)])) }
        }
        if !custom.isEmpty {
            var lines = custom.components(separatedBy: "\n")
            if !page.customNewLine, !paras.isEmpty {
                let first = lines.removeFirst()
                paras[paras.count - 1].runs.append(run(" " + first, page.customStyle))
                for l in lines { paras.append(("center", [run(l, page.customStyle)])) }
            } else {
                let align = page.customNewLine ? page.customAlign.rawValue : "center"
                for l in lines { paras.append((align, [run(l, page.customStyle)])) }
            }
        }
        return paras.map { ["align": $0.align, "runs": $0.runs] }
    }

    static func bounds(_ r: CGRect) -> [Double] {
        func q(_ v: CGFloat) -> Double { return (Double(v) * 1000).rounded() / 1000 }
        return [q(r.minY), q(r.minX), q(r.maxY), q(r.maxX)]       // InDesign's order: top, left, bottom, right
    }

    /// One page of the job: its frames exactly as the grid draws them (crops and turns included): each frame's
    /// bounds, where the whole picture lies (imageBounds) and its quarter turns clockwise; its caption.
    static func pageJob(_ page: IBPage, global: String, custom: String, settings s: IBSettings, aspect: (String) -> CGFloat?,
                        turns: (String) -> Int = { _ in 0 }, numbered: [String] = [], highlights: [String: IBHighlight] = [:],
                        missing: Set<String> = [], shots: [String] = []) -> [String: Any] {
        let geo = IBGeometry.page(page, settings: s, aspect: aspect, turns: turns)
        // alpha.117: a placeholder is a coloured frame with its text; a highlight a 25 % wash, a thick edge and its
        // text over the picture; a missing picture (exported anyway after the preflight) an empty frame
        func marks(_ fr: inout [String: Any], _ path: String) {
            if let ph = IBPlaceholder.from(path) {
                let sw = IBSwatch.named(ph.color)
                fr["placeholder"] = ["text": ph.text, "color": sw.name, "rgb": sw.rgb, "textRGB": sw.textRGB] as [String: Any]
                fr.removeValue(forKey: "image")
            } else if missing.contains(path) {
                fr["missing"] = true
            }
            if let h = highlights[path] {
                let sw = IBSwatch.named(h.color)
                fr["highlight"] = ["text": h.text, "color": sw.name, "rgb": sw.rgb, "outlineRGB": sw.lightText ? [255, 255, 255] : [0, 0, 0]] as [String: Any]
            }
        }
        if let ref = page.customRef {
            // the layout's own page is brought in by InDesign; the pictures go into its labelled slots
            var frames: [[String: Any]] = []
            for (i, slot) in geo.slots.enumerated() where i < page.images.count {
                guard let k = page.slot(of: page.images[i]) else { continue }
                var fr: [String: Any] = ["slot": k, "bounds": bounds(slot.frame), "imageBounds": bounds(slot.image), "image": page.images[i], "quarters": slot.quarters]
                marks(&fr, page.images[i])
                frames.append(fr)
            }
            // the numbered custom captions, each with its own alignment and style, into "custom caption <n>"
            var nums: [[String: Any]] = []
            for (k, r) in ref.numbered.enumerated() where r != .zero && k < page.customs.count {
                let ct = page.customs[k]
                var one = page
                one.customNewLine = true
                one.customAlign = ct.align
                one.customStyle = ct.style
                let text = k < numbered.count ? numbered[k] : ct.text
                nums.append(["n": k + 1, "paragraphs": captionParagraphs(global: "", custom: text, page: one, settings: s)])
            }
            let split = ref.customCaption != nil
            let g = captionParagraphs(global: global, custom: split ? "" : custom, page: page, settings: s)
            let c = split ? captionParagraphs(global: "", custom: custom, page: page, settings: s) : []
            return ["id": page.id, "frames": frames,
                    "custom": ["id": ref.id, "name": ref.name, "idml": (layoutsFolder as NSString).appendingPathComponent(ref.id + ".idml")],
                    "captionGlobal": g, "captionCustom": c, "numbered": nums, "family": s.fontFamily]
        }
        var frames: [[String: Any]] = []
        for (i, slot) in geo.slots.enumerated() where i < page.images.count {
            var fr: [String: Any] = ["bounds": bounds(slot.frame), "imageBounds": bounds(slot.image), "image": page.images[i], "quarters": slot.quarters]
            marks(&fr, page.images[i])
            frames.append(fr)
        }
        let paras = captionParagraphs(global: global, custom: custom, page: page, settings: s)
        // alpha.128: a caption under each picture, in the custom caption's alignment and style
        var shotCaps: [[String: Any]] = []
        for (i, r) in geo.shotCaps.enumerated() where i < page.images.count {
            var one = page
            one.customNewLine = true
            let text = i < shots.count ? shots[i] : (page.shots[page.images[i]] ?? "")
            if text.isEmpty { continue }
            shotCaps.append(["bounds": bounds(r), "rotated": false, "paragraphs": captionParagraphs(global: "", custom: text, page: one, settings: s)])
        }
        return ["id": page.id, "frames": frames, "family": s.fontFamily, "shotCaptions": shotCaps,
                "caption": ["bounds": bounds(geo.caption), "rotated": geo.captionRotated, "paragraphs": paras] as [String: Any]]
    }
}

/// alpha.133 (user: a progress bar while exporting): how far an export is - the documents made, plus the one InDesign
/// is making estimated from its pages and this Mac's pace (never more than 95 % of it until it is done).
enum IBProgress {
    static func fraction(docPages: [Int], index: Int, elapsed: Double, secondsPerPage: Double) -> Double {
        let pages = docPages.map { max(1, $0) }
        let total = pages.reduce(0, +)
        guard total > 0 else { return 0 }
        let i = max(0, min(index, pages.count))
        let done = pages.prefix(i).reduce(0, +)
        var inDoc = 0.0
        if i < pages.count {
            let est = max(1, Double(pages[i]) * max(0.1, secondsPerPage))
            inDoc = min(0.95, max(0, elapsed) / est) * Double(pages[i])
        }
        return min(1, (Double(done) + inDoc) / Double(total))
    }

    /// The progress bar's text (alpha.135).
    static func text(fraction: Double, waiting: Int, title: String) -> String {
        return "Exporting \(Int((max(0, min(1, fraction)) * 100).rounded())) %" + (waiting > 0 ? " \u{00B7} \(waiting) waiting" : "") + " \u{2014} " + title
    }

    /// A row of controls `widths` wide, right-aligned at `right`, `gap` apart, left to right: (x, width) each.
    static func rowFrames(widths: [CGFloat], right: CGFloat, gap: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        var x = right
        var out: [(x: CGFloat, width: CGFloat)] = []
        for w in widths.reversed() {
            x -= w
            out.insert((x: x, width: w), at: 0)
            x -= gap
        }
        return out
    }
}

/// Runs an export: one InDesign document per set, each under a free name, one after another (Stop between).
final class IBExporter {
    let env: IBInDesignEnv
    init(env: IBInDesignEnv) { self.env = env }

    func run(_ sets: [IBExportSet], folder: String, outputs o: IBOutputs, settings s: IBSettings, template: String,
             captions: [String: (global: String, custom: String)], aspect: (String) -> CGFloat?, turns: [String: Int] = [:],
             numbered: [String: [String]] = [:], highlights: [String: IBHighlight] = [:], missing: Set<String> = [],
             shots: [String: [String]] = [:],
             binderLabel: (IBExportSet) -> String, stop: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) -> IBExportReport {
        var rep = IBExportReport()
        for (k, one) in sets.enumerated() {
            if stop() { rep.stopped = true; break }
            progress(k, sets.count)
            // alpha.166: a name also free in the IDML's own folder (Live Binder)
            let idf = o.idmlFolder
            let base = IBExport.freeBase(one.base, folder: folder, exists: { [unowned self] p in
                self.env.exists(p) || (idf.map { self.env.exists(($0 as NSString).appendingPathComponent(IBNames.base(p))) } ?? false)
            })
            let p = IBExport.paths(base, folder: folder, o)
            let pages = one.pages.filter { !$0.isMarker }.map { pg -> [String: Any] in      // markers are never exported
                let c = captions[pg.id] ?? (global: "", custom: "")
                return IBExport.pageJob(pg, global: c.global, custom: c.custom, settings: s, aspect: aspect, turns: { turns[$0] ?? 0 },
                                        numbered: numbered[pg.id] ?? [], highlights: highlights, missing: missing, shots: shots[pg.id] ?? [])
            }
            let job: [String: Any] = ["action": "export", "template": template, "pages": pages,
                                      "indd": p.indd ?? "", "idml": p.idml ?? "", "pdf": p.pdf ?? "", "view": p.view ?? "",
                                      "pdfPreset": s.pdfPreset, "viewPreset": s.viewPreset, "binder": binderLabel(one)]
            let r = env.run(job, timeout: 180 + 20 * Double(one.pages.count))
            guard let res = r.result else { rep.failed.append((base, r.error ?? "InDesign gave no answer")); continue }
            for line in res["log"] as? [String] ?? [] where !rep.notes.contains(line) { rep.notes.append(line) }
            if (res["ok"] as? Bool) == true {
                rep.made += res["made"] as? [String] ?? []
            } else {
                rep.failed.append((base, res["error"] as? String ?? "InDesign reported a failure"))
            }
        }
        progress(sets.count, sets.count)
        return rep
    }
}

/// InDesign on this Mac, through osascript (BinderDrop's way: the job travels inside the script and the result
/// comes back as its value, so no job or result file is written).
final class IBInDesignMac: IBInDesignEnv {
    let script: String
    /// The InDesign to ask (its .app path); "" = the one Launch Services opens.
    var appPath = ""

    init(script: String) { self.script = script }

    func exists(_ path: String) -> Bool { return FileManager.default.fileExists(atPath: path) }

    /// JSON with every non-ASCII character as \uXXXX (the script travels as ASCII).
    static func asciiJSON(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: []), let s = String(data: d, encoding: .utf8) else { return "{}" }
        var out = ""
        for u in s.utf16 {
            if u < 128 { out.unicodeScalars.append(UnicodeScalar(u)!) } else { out += String(format: "\\u%04x", Int(u)) }
        }
        return out
    }

    static func asString(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    var target: String {
        if appPath.hasSuffix(".app") {
            let name = String(((appPath as NSString).lastPathComponent).dropLast(4))
            return "application " + IBInDesignMac.asString(name)
        }
        return "application id \"com.adobe.InDesign\""
    }

    func run(_ job: [String: Any], timeout: Double) -> (result: [String: Any]?, error: String?) {
        if script.isEmpty { return (nil, "The InDesign script is missing from the plugin") }
        let jsx = "var JOB = \(IBInDesignMac.asciiJSON(job));\n\(script)\nser(R);\n"
        let apple = "with timeout of \(Int(timeout)) seconds\ntell \(target)\ndo script \(IBInDesignMac.asString(jsx)) language javascript\nend tell\nend timeout\n"
        let p = Process()
        p.launchPath = "/usr/bin/osascript"
        p.arguments = ["-"]
        let inP = Pipe(), outP = Pipe(), errP = Pipe()
        p.standardInput = inP
        p.standardOutput = outP
        p.standardError = errP
        var out = Data(), err = Data()
        let group = DispatchGroup()
        group.enter(); DispatchQueue.global().async { out = outP.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter(); DispatchQueue.global().async { err = errP.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        p.launch()
        inP.fileHandleForWriting.write(apple.data(using: .utf8) ?? Data())
        inP.fileHandleForWriting.closeFile()
        if group.wait(timeout: .now() + timeout + 60) == .timedOut {
            p.terminate()
            return (nil, "InDesign did not answer within \(Int(timeout / 60) + 1) minutes")
        }
        p.waitUntilExit()
        let text = (String(data: out, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = text.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] { return (j, nil) }
        let e = (String(data: err, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (nil, e.isEmpty ? "InDesign returned no result" : e)
    }
}

/// One export in InstaBinder's queue (alpha.115): its title, state and the work it does (off the main thread).
final class IBExportJob {
    enum State { case waiting, working, done, failed, stopped }
    let title: String
    var state = State.waiting
    var detail = ""
    /// alpha.133 (progress bar): the pages of each InDesign document of this export, the one InDesign is making
    /// (its index) and since when.
    var docPages: [Int] = []
    var docIndex = 0
    var docStarted = Date()
    var live = false
    let stop = PluginAtomicInt()
    var work: ((IBExportJob) -> Void)?
    init(title: String) { self.title = title }
}
