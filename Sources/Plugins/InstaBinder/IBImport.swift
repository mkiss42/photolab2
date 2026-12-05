// IBImport.swift - InstaBinder release 4: opening a binder made in InDesign (docs/INSTABINDER.md section 7).
// InstaBinder's own .indd / .idml carry the whole binder as a document label ("instabinder"): read as it was.
// An IDML's label is read here, without InDesign (the IDML is a zip: /usr/bin/unzip -p prints designmap.xml,
// nothing is written). Anything else (BinderDrop's binders, hand-made ones, an .indd) is read by InDesign
// (ib_engine.jsx "read": every page's picture frames with their links, and its text) and rebuilt as well as
// possible: pages with 1-4 pictures, arranged as they stand, their text kept as the page's own caption.

import Foundation
import CoreGraphics

enum IBImport {
    /// The "instabinder" label of an IDML, or nil (not one of InstaBinder's, or not readable).
    static func idmlLabel(_ path: String) -> String? {
        let p = Process()
        p.launchPath = "/usr/bin/unzip"
        p.arguments = ["-p", path, "designmap.xml"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        var data = Data()
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global().async { data = out.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        p.launch()
        if g.wait(timeout: .now() + 30) == .timedOut { p.terminate(); return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0, !data.isEmpty, let xml = try? XMLDocument(data: data, options: []) else { return nil }
        let nodes = (try? xml.nodes(forXPath: "//KeyValuePair[@Key='instabinder']/@Value")) ?? []
        return nodes.first?.stringValue
    }

    /// A binder file from InstaBinder's own label (exact), or nil.
    static func fromLabel(_ label: String) -> IBBinderFile? {
        guard let d = label.data(using: .utf8) else { return nil }
        return IBBinderFile.read(d)
    }

    struct Frame {
        let path: String
        let rect: CGRect        // page points
    }

    /// Pages rebuilt from what InDesign read: (pages, pages left out, pictures missing).
    static func pages(fromRead read: [[String: Any]]) -> (pages: [IBPage], skipped: Int, missing: Int) {
        var out: [IBPage] = []
        var skipped = 0, missing = 0
        for pg in read {
            var frames: [Frame] = []
            for f in pg["frames"] as? [[String: Any]] ?? [] {
                guard let path = f["path"] as? String, path.hasPrefix("/"), let b = f["bounds"] as? [Any], b.count == 4 else { continue }
                let n = b.compactMap { ibNumber($0) }
                guard n.count == 4 else { continue }
                frames.append(Frame(path: path, rect: CGRect(x: n[1], y: n[0], width: n[3] - n[1], height: n[2] - n[0])))
                if ibBool(f["missing"], false) { missing += 1 }
            }
            if frames.isEmpty || frames.count > 4 { skipped += 1; continue }
            let (layout, ordered) = arrange(frames)
            var page = IBPage()
            page.layout = layout
            page.images = ordered.map { $0.path }
            let text = (pg["texts"] as? [String] ?? []).map { $0.replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            if !text.isEmpty { page.overrideGlobal = true; page.global = text }
            out.append(page)
        }
        return (out, skipped, missing)
    }

    /// The layout the frames stand in, and the frames in that layout's cell order.
    static func arrange(_ fr: [Frame]) -> (IBLayout, [Frame]) {
        let tol: CGFloat = 12
        func sameRow(_ a: Frame, _ b: Frame) -> Bool { return abs(a.rect.midY - b.rect.midY) < tol }
        func sameCol(_ a: Frame, _ b: Frame) -> Bool { return abs(a.rect.midX - b.rect.midX) < tol }
        let byY = fr.sorted { $0.rect.midY == $1.rect.midY ? $0.rect.midX < $1.rect.midX : $0.rect.midY < $1.rect.midY }
        let byX = fr.sorted { $0.rect.midX < $1.rect.midX }
        switch fr.count {
        case 1: return (.one, fr)
        case 2: return sameRow(fr[0], fr[1]) ? (.h2, byX) : (.v2, byY)
        case 3:
            if sameRow(byX[0], byX[1]) && sameRow(byX[1], byX[2]) { return (.h3, byX) }
            if sameCol(byY[0], byY[1]) && sameCol(byY[1], byY[2]) { return (.v3, byY) }
            let tall = fr.max { $0.rect.height < $1.rect.height }!
            let wide = fr.max { $0.rect.width < $1.rect.width }!
            let rest: (Frame) -> [Frame] = { big in fr.filter { $0.path != big.path || $0.rect != big.rect } }
            let otherHeight = rest(tall).map({ $0.rect.height }).max() ?? 0
            let otherWidth = rest(wide).map({ $0.rect.width }).max() ?? 0
            if tall.rect.height > 1.5 * otherHeight {
                let others = rest(tall).sorted { $0.rect.midY < $1.rect.midY }
                return tall.rect.midX < others[0].rect.midX ? (.l3, [tall] + others) : (.r3, others + [tall])
            }
            if wide.rect.width > 1.5 * otherWidth {
                let others = rest(wide).sorted { $0.rect.midX < $1.rect.midX }
                return wide.rect.midY < others[0].rect.midY ? (.t3, [wide] + others) : (.b3, others + [wide])
            }
            return (.h3, byX)
        default:
            let top = Array(byY.prefix(2)).sorted { $0.rect.midX < $1.rect.midX }
            let bottom = Array(byY.suffix(2)).sorted { $0.rect.midX < $1.rect.midX }
            return (.q4, top + bottom)
        }
    }
}
