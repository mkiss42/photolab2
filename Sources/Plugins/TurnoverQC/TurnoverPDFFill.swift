// TurnoverPDFFill.swift - Turnover QC plugin (alpha.59): fills the Turnover / Archive / Alert forms and
// flattens them into one PDF, drawing the text itself so it always fits (TQCPDFFill.m of the app):
//   * single-line fields: the size goes down until the whole value fits; if that would be smaller
//     than the minimum and the box is tall enough, it wraps instead;
//   * multi-line fields: the value wraps at "/", "_", "-" or spaces and the size goes down until it fits.
// The PDF is made in memory; PhotoLab saves it (host.files.writeNew).

import AppKit
import PDFKit
import CoreText

enum TQCPDFFill {
    static let minFontSize: CGFloat = 6
    static let leading: CGFloat = 1.15, defaultSize: CGFloat = 10, sizeStep: CGFloat = 0.25, absoluteMin: CGFloat = 3
    static let ascent: CGFloat = 718, descent: CGFloat = -207     // Helvetica, per 1000 units

    static func font(_ bold: Bool, _ size: CGFloat) -> CTFont {
        return CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
    }

    static func line(_ text: String, _ bold: Bool, _ size: CGFloat) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font(bold, size),
                                                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs) as CFAttributedString)
    }

    static func width(_ text: String, _ bold: Bool, _ size: CGFloat) -> CGFloat {
        if text.isEmpty { return 0 }
        return CGFloat(CTLineGetTypographicBounds(line(text, bold, 100), nil, nil, nil)) * size / 100
    }

    // MARK: wrapping

    static func splitPoints(_ line: [Character]) -> [Int] {
        var pts: [Int] = []
        for (i, c) in line.enumerated() {
            if c == "/" || c == "_" || c == "-" || c == "\\" { pts.append(i + 1) } else if c == " " { pts.append(i) }
        }
        return pts
    }

    static func wrapLine(_ line: String, _ maxW: CGFloat, _ size: CGFloat, _ bold: Bool) -> [String] {
        var out: [String] = []
        var rest = Array(line)
        while !rest.isEmpty && width(String(rest), bold, size) > maxW {
            var best = -1
            for p in splitPoints(rest) where p > 0 && p < rest.count {
                if width(TQC.rstripChars(String(rest[..<p]), " "), bold, size) <= maxW { best = p } else { break }
            }
            if best < 0 {
                best = 1
                while best < rest.count && width(String(rest[..<(best + 1)]), bold, size) <= maxW { best += 1 }
            }
            out.append(TQC.rstripChars(String(rest[..<best]), " "))
            rest = Array(String(rest[best...]).drop(while: { $0 == " " }))
        }
        out.append(String(rest))
        return out
    }

    static func wrapText(_ text: String, _ maxW: CGFloat, _ size: CGFloat, _ bold: Bool) -> [String] {
        return text.components(separatedBy: "\n").flatMap { wrapLine($0, maxW, size, bold) }
    }

    /// The lines and the text size.
    static func fitText(_ text: String, width boxW: CGFloat, height boxH: CGFloat, size size0: CGFloat, multiline: Bool, bold: Bool) -> ([String], CGFloat) {
        let minSize = min(minFontSize, size0)
        func r(_ s: CGFloat) -> CGFloat { return (s * 100).rounded() / 100 }
        if !multiline && !text.contains("\n") {
            var full = width(text, bold, 1)
            if full <= 0 { full = 1 }
            let byHeight = boxH > 0 ? boxH / 0.93 : size0
            let size = min(size0, min(boxW / full, max(byHeight, absoluteMin)))
            if size >= size0 - 1e-6 { return ([text], size) }
            var s = size0
            while s >= max(size + 1, minSize) - 1e-9 {
                let lines = wrapText(text, boxW, r(s), bold)
                if lines.count > 1 && CGFloat(lines.count) * r(s) * leading <= boxH { return (lines, r(s)) }
                s -= sizeStep
            }
            return ([text], max(size, 0.5))
        }
        var s = size0
        while s >= minSize - 1e-9 {
            let lines = wrapText(text, boxW, r(s), bold)
            if CGFloat(lines.count) * r(s) * leading <= boxH || boxH <= 0 { return (lines, r(s)) }
            s -= sizeStep
        }
        s = minSize - sizeStep
        while s >= absoluteMin - 1e-9 {
            let lines = wrapText(text, boxW, r(s), bold)
            if CGFloat(lines.count) * r(s) * leading <= boxH { return (lines, r(s)) }
            s -= sizeStep
        }
        return (wrapText(text, boxW, absoluteMin, bold), absoluteMin)
    }

    // MARK: the forms

    static func kv(_ a: PDFAnnotation, _ key: String) -> Any? {
        let d = a.annotationKeyValues
        return d[AnyHashable(key)] ?? d[AnyHashable(PDFAnnotationKey(rawValue: key))] ?? d[AnyHashable(key as NSString)]
    }

    static func isWidget(_ a: PDFAnnotation) -> Bool { return TQC.stripChars(a.type ?? "", "/") == "Widget" }

    static func names(of a: PDFAnnotation) -> [String] {
        var out: [String] = []
        let full = a.fieldName ?? ""
        if !full.isEmpty {
            out.append(full)
            if let last = full.components(separatedBy: ".").last, !last.isEmpty, last != full { out.append(last) }
        }
        if let t = kv(a, "/T") as? String, !t.isEmpty, !out.contains(t) { out.append(t) }
        return out
    }

    static func fieldNames(_ pdf: String) -> Set<String>? {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: pdf)) else { return nil }
        var names = Set<String>()
        for i in 0..<doc.pageCount { for a in doc.page(at: i)?.annotations ?? [] where isWidget(a) { names.formUnion(self.names(of: a)) } }
        return names
    }

    /// Font resource, size and colour from a /DA string ("/Helv 10 Tf 0 g").
    static func parseDA(_ da: String) -> (String?, CGFloat, CGColor) {
        let toks = TQC.collapse(da).components(separatedBy: " ")
        var font: String? = nil, size: CGFloat = 0
        var comps: [CGFloat] = [0, 0, 0, 1], kind = 0
        func n(_ i: Int) -> CGFloat { return CGFloat(Double(toks[i]) ?? 0) }
        for (i, t) in toks.enumerated() {
            if t == "Tf" && i >= 2 { font = TQC.stripChars(toks[i - 2], "/"); size = n(i - 1) }
            else if t == "g" && i >= 1 { kind = 0; comps[0] = n(i - 1) }
            else if t == "rg" && i >= 3 { kind = 1; comps = [n(i - 3), n(i - 2), n(i - 1), 1] }
            else if t == "k" && i >= 4 { kind = 2; comps = [n(i - 4), n(i - 3), n(i - 2), n(i - 1)] }
        }
        let color: CGColor
        if kind == 0 { color = CGColor(colorSpace: CGColorSpaceCreateDeviceGray(), components: [comps[0], 1])! }
        else if kind == 1 { color = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [comps[0], comps[1], comps[2], 1])! }
        else { color = CGColor(colorSpace: CGColorSpaceCreateDeviceCMYK(), components: [comps[0], comps[1], comps[2], comps[3], 1])! }
        return (font, size, color)
    }

    static func borderWidth(_ a: PDFAnnotation) -> CGFloat {
        var hasBorderColor = false
        let mk = kv(a, "/MK")
        if let d = mk as? [AnyHashable: Any] {
            let bc = d[AnyHashable("/BC")]
            hasBorderColor = (bc as? [Any]).map { !$0.isEmpty } ?? (bc != nil)
        } else if let ac = mk as? PDFAppearanceCharacteristics {
            hasBorderColor = ac.borderColor != nil
        }
        if !hasBorderColor { return 0 }
        return a.border?.lineWidth ?? 1
    }

    struct Field {
        let value: String, rect: CGRect, size: CGFloat, bold: Bool, align: Int, multiline: Bool, bw: CGFloat, color: CGColor
    }

    static func draw(_ fd: Field, _ ctx: CGContext) {
        let x1 = fd.rect.minX, x2 = fd.rect.maxX, y1 = fd.rect.minY, y2 = fd.rect.maxY
        let size0 = fd.size > 0 ? fd.size : defaultSize
        let padX = 2 + fd.bw, padY = 1 + fd.bw
        let boxW = max(1, (x2 - x1) - 2 * padX), boxH = max(1, (y2 - y1) - 2 * padY)
        let text = fd.value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let (lines, size) = fitText(text, width: boxW, height: boxH, size: size0, multiline: fd.multiline, bold: fd.bold)
        let asc = ascent * size / 1000, desc = descent * size / 1000, lead = size * leading
        let baseline: CGFloat
        if fd.multiline || lines.count > 1 {
            let blockH = asc - desc + lead * CGFloat(lines.count - 1)
            let top = fd.multiline ? y2 - padY : y1 + padY + (boxH + blockH) / 2
            baseline = top - asc
        } else {
            baseline = y1 + ((y2 - y1) - (asc - desc)) / 2 - desc
        }
        ctx.saveGState()
        ctx.setFillColor(fd.color)
        ctx.textMatrix = .identity
        for (i, l) in lines.enumerated() {
            let w = width(l, fd.bold, size)
            let x = fd.align == 1 ? x1 + ((x2 - x1) - w) / 2 : (fd.align == 2 ? x2 - padX - w : x1 + padX)
            ctx.textPosition = CGPoint(x: x, y: baseline - CGFloat(i) * lead)
            CTLineDraw(line(l, fd.bold, size), ctx)
        }
        ctx.restoreGState()
    }

    /// The three forms filled, one flattened PDF in memory. `notes` gets warnings ("Alert.pdf has no field named ...").
    static func fill(_ paths: [String], _ valuesList: [[String: String]], notes: inout [String]) -> (Data?, String?) {
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            return (nil, "The PDF could not be made.")
        }
        for (t, path) in paths.enumerated() {
            let name = TQC.base(path), values = valuesList[t]
            guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { ctx.closePDF(); return (nil, name + " could not be opened as a PDF.") }
            if doc.isLocked && !doc.unlock(withPassword: "") { ctx.closePDF(); return (nil, name + " is password protected.") }
            var found = Set<String>()
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                var todo: [Field] = []
                for a in page.annotations where isWidget(a) {
                    guard let key = names(of: a).first(where: { values[$0] != nil }) else { continue }
                    found.insert(key)
                    let flags = (kv(a, "/F") as? NSNumber)?.intValue ?? 0
                    page.removeAnnotation(a)
                    if flags & ((1 << 1) | (1 << 5)) != 0 { continue }       // hidden / no view
                    let da = kv(a, "/DA") as? String
                    var (fontRes, size, color) = parseDA(da ?? "")
                    if size <= 0 && da == nil, let f = a.font { size = f.pointSize }
                    let probe = "\(fontRes ?? "") \(a.font?.fontName ?? "")".lowercased()
                    let bold = probe.contains("bold") || ["hebo", "hebd"].contains((fontRes ?? "").lowercased())
                    let align = a.alignment == .center ? 1 : (a.alignment == .right ? 2 : 0)
                    let ff = (kv(a, "/Ff") as? NSNumber)?.intValue ?? 0
                    let multiline = a.isMultiline || ff & (1 << 12) != 0
                    todo.append(Field(value: values[key]!, rect: a.bounds, size: size, bold: bold, align: align, multiline: multiline,
                                      bw: borderWidth(a), color: color))
                    _ = fontRes
                }
                let box = page.bounds(for: .cropBox)
                let rot = ((page.rotation % 360) + 360) % 360
                var media = (rot == 90 || rot == 270) ? CGRect(x: 0, y: 0, width: box.height, height: box.width) : CGRect(x: 0, y: 0, width: box.width, height: box.height)
                ctx.beginPage(mediaBox: &media)
                page.displaysAnnotations = true
                page.draw(with: .cropBox, to: ctx)
                ctx.saveGState()
                ctx.concatenate(page.transform(for: .cropBox))
                for fd in todo { draw(fd, ctx) }
                ctx.restoreGState()
                ctx.endPage()
            }
            let missing = values.keys.filter { !found.contains($0) }.sorted()
            if !missing.isEmpty {
                notes.append("\(name) has no field named \(missing.joined(separator: ", ")), so \(missing.count > 1 ? "those values aren\u{2019}t" : "that value isn\u{2019}t") on the page.")
            }
        }
        ctx.closePDF()
        return (out as Data, nil)
    }

    /// [(name, "ok" | "missing" | "problem", detail)]
    static func checkTemplates(_ folder: String) -> [(String, String, String)] {
        let sample = TQCPaperwork.templateValues(["collection_name": "x", "date_shot": "x", "asset_path": "a/b", "creator_name": "x"])
        var out: [(String, String, String)] = []
        for name in TQCPaperwork.templateNames {
            let path = TQC.join(folder, name)
            if !TQC.isFile(path) { out.append((name, "missing", "not in the templates folder")); continue }
            guard let fields = fieldNames(path) else { out.append((name, "problem", "can\u{2019}t be read (could not be opened as a PDF)")); continue }
            let absent = (sample[name] ?? [:]).keys.sorted().filter { !fields.contains($0) }
            out.append(absent.isEmpty ? (name, "ok", "") : (name, "problem", "has no field named " + absent.joined(separator: ", ")))
        }
        return out
    }

    /// The paperwork PDF and its file name, or an error.
    static func generate(_ job: [String: Any], folder: String, notes: inout [String]) -> (Data?, String, String?) {
        let values = TQCPaperwork.templateValues(job)
        let missing = TQCPaperwork.templateNames.filter { !TQC.isFile(TQC.join(folder, $0)) }
        let name = TQCPaperwork.safeFilename(TQC.str(job["collection_name"])) + " - RF.pdf"
        if !missing.isEmpty {
            return (nil, name, "\(missing.joined(separator: ", ")) \(missing.count == 1 ? "is" : "are") missing from the templates folder (\(folder)).")
        }
        let (data, err) = fill(TQCPaperwork.templateNames.map { TQC.join(folder, $0) }, TQCPaperwork.templateNames.map { values[$0]! }, notes: &notes)
        return (data, name, err)
    }
}
