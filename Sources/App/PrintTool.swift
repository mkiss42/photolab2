// PrintTool.swift
// 1.0.0-alpha.138 (user, P33): Print - contact sheets, prints for layouts and boards, placeholders to pin up.
// Not fine-art prints, proofs or anything delivered (InstaBinder and the lab's RIPs do those). Ported from the
// Elvis Browser's print tools, for pictures on drives and in Elvis alike:
//   layouts  1-up (picture on the top half, its text below), 2-up, 6-up, 12-up, and Board (one picture as
//            large as the page, the page turned to the picture; the text centred under it);
//   text     a File Info preset (the same {variables} as File Info beside the preview), chosen per layout;
//   Enhance  one checkbox: each picture's tones spread over the whole range (levels from the histogram, then
//            the middle tone set to mid-grey), so a flat HDR or a dark DNG is readable on a black-and-white
//            office copier. Never changes a file.
// Pictures: the embedded preview (drives) or Elvis's 1600 px preview (Elvis; never an original, so never a tape
// restore). A picture that can't be had is never printed as a blank: the page says "not available" in its place,
// and Print says so before anything is sent to the printer. Printing is macOS's own Print dialog (which also
// saves PDFs); nothing is written by PhotoLab.

import AppKit
import ImageIO
import Quartz

enum PrintKind: String {
    case one = "1", two = "2", six = "6", twelve = "12", board = "board"

    static let all: [PrintKind] = [.one, .two, .six, .twelve, .board]

    var title: String {
        switch self {
        case .one: return "1 per page (picture and its text)"
        case .two: return "2 per page"
        case .six: return "6 per page"
        case .twelve: return "12 per page"
        case .board: return "Board (one picture, as large as the page)"
        }
    }

    var perPage: Int {
        switch self {
        case .one, .board: return 1
        case .two: return 2
        case .six: return 6
        case .twelve: return 12
        }
    }

    /// Text size under the pictures.
    var fontSize: CGFloat {
        switch self {
        case .one: return 10
        case .board: return 13
        case .two: return 9
        case .six: return 8
        case .twelve: return 7
        }
    }

    /// Largest picture side worth fetching for this layout (pixels).
    var pixels: Int {
        switch self {
        case .one, .two, .board: return 1600
        case .six: return 1000
        case .twelve: return 800
        }
    }
}

/// Where pictures and text go on a page (top-left origin, points). Pure geometry: --phototest checks it.
enum PrintLayout {
    static let margin: CGFloat = 36
    static let footer: CGFloat = 16

    static let papers: [(name: String, size: CGSize)] = [
        ("US Letter", CGSize(width: 612, height: 792)), ("A4", CGSize(width: 595, height: 842)),
        ("US Legal", CGSize(width: 612, height: 1008)), ("Tabloid (11 x 17)", CGSize(width: 792, height: 1224)),
    ]

    /// The page for one sheet: portrait paper, except Board, which turns to the picture.
    static func page(_ kind: PrintKind, paper: CGSize, pictureIsWide: Bool) -> CGSize {
        let portrait = CGSize(width: min(paper.width, paper.height), height: max(paper.width, paper.height))
        if kind == .board && pictureIsWide { return CGSize(width: portrait.height, height: portrait.width) }
        return portrait
    }

    /// The picture box and the text box of each slot on a page.
    static func slots(_ kind: PrintKind, page: CGSize) -> [(picture: CGRect, text: CGRect)] {
        let m = margin, w = page.width, h = page.height
        switch kind {
        case .one:
            let pic = CGRect(x: m, y: m, width: w - 2 * m, height: h / 2 - m)
            let txt = CGRect(x: m, y: h / 2 + m / 2, width: w - 2 * m, height: h / 2 - m / 2 - m - footer)
            return [(pic, txt)]
        case .board:
            let textH: CGFloat = 52
            let pic = CGRect(x: m, y: m, width: w - 2 * m, height: h - 2 * m - textH - 8)
            let txt = CGRect(x: m, y: h - m - textH, width: w - 2 * m, height: textH)
            return [(pic, txt)]
        case .two, .six, .twelve:
            let cols = kind == .two ? 1 : (kind == .six ? 2 : 3)
            let rows = kind == .two ? 2 : (kind == .six ? 3 : 4)
            let textH: CGFloat = kind == .two ? 118 : (kind == .six ? 58 : 40)
            let gap: CGFloat = 18
            let cellW = (w - 2 * m - CGFloat(cols - 1) * gap) / CGFloat(cols)
            let cellH = (h - 2 * m - footer - CGFloat(rows - 1) * gap) / CGFloat(rows)
            var out: [(picture: CGRect, text: CGRect)] = []
            for r in 0..<rows {
                for c in 0..<cols {
                    let x = m + CGFloat(c) * (cellW + gap), y = m + CGFloat(r) * (cellH + gap)
                    out.append((CGRect(x: x, y: y, width: cellW, height: cellH - textH - 4),
                                CGRect(x: x, y: y + cellH - textH, width: cellW, height: textH)))
                }
            }
            return out
        }
    }

    /// A picture of `size` as large as fits in `box`, at its top (centred across; centred both ways for Board).
    static func fit(_ size: CGSize, in box: CGRect, centreVertically: Bool) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: box.midX - w / 2, y: centreVertically ? box.midY - h / 2 : box.minY, width: w, height: h)
    }

    static func pages(_ kind: PrintKind, count: Int) -> Int {
        return count == 0 ? 0 : (count + kind.perPage - 1) / kind.perPage
    }
}

/// Enhance: readable on a black-and-white copier (levels from the histogram, then the middle tone to mid-grey).
enum PrintEnhance {
    static func apply(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let raw = ctx.data else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var hist = [Int](repeating: 0, count: 256)
        let n = w * h
        for i in 0..<n {
            let o = i * 4
            let l = (299 * Int(px[o]) + 587 * Int(px[o + 1]) + 114 * Int(px[o + 2])) / 1000
            hist[l] += 1
        }
        guard let lut = lookup(hist, count: n) else { return img }
        for i in 0..<n {
            let o = i * 4
            px[o] = lut[Int(px[o])]
            px[o + 1] = lut[Int(px[o + 1])]
            px[o + 2] = lut[Int(px[o + 2])]
        }
        return ctx.makeImage()
    }

    /// The tone curve for a luminance histogram: 0.5 % and 99.5 % to black and white, then a gamma that puts
    /// the median at mid-grey (limited, so a picture of a night sky stays a night). nil: nothing to spread.
    static func lookup(_ hist: [Int], count n: Int) -> [UInt8]? {
        guard n > 0, hist.count == 256 else { return nil }
        func percentile(_ p: Double) -> Int {
            let target = Int(Double(n) * p)
            var acc = 0
            for v in 0..<256 { acc += hist[v]; if acc > target { return v } }
            return 255
        }
        let lo = percentile(0.005), hi = percentile(0.995), med = percentile(0.5)
        if hi - lo < 4 { return nil }
        let m = min(0.95, max(0.05, Double(med - lo) / Double(hi - lo)))
        let gamma = min(2.2, max(0.45, log(0.5) / log(m)))
        var lut = [UInt8](repeating: 0, count: 256)
        for v in 0..<256 {
            let t = min(1, max(0, Double(v - lo) / Double(hi - lo)))
            lut[v] = UInt8(max(0, min(255, (pow(t, gamma) * 255).rounded())))
        }
        return lut
    }
}

/// One picture to print: where it is, its picture (JPEG, small in the PDF) and its text.
final class PrintItem {
    let entry: FileEntry
    var jpeg: Data?
    var enhanced: Data?
    var text = ""
    var problem: String?
    init(_ e: FileEntry) { entry = e }

    var isElvis: Bool { return ElvisCatalog.isElvis(entry.path) }
    var displayPath: String { return isElvis ? ElvisCatalog.elvisPath(entry.path) : entry.path }
}

enum PrintRenderer {
    /// JPEG data as a CGImage that a PDF keeps as JPEG (small PDFs).
    static func image(_ d: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// The whole job as PDF pages (in memory; printed by macOS's Print dialog).
    static func pdf(_ items: [PrintItem], kind: PrintKind, paper: CGSize, enhance: Bool) -> Data? {
        let out = NSMutableData()
        guard !items.isEmpty, let consumer = CGDataConsumer(data: out as CFMutableData) else { return nil }
        var box = CGRect(origin: .zero, size: paper)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        let pages = PrintLayout.pages(kind, count: items.count)
        for p in 0..<pages {
            let slice = Array(items[(p * kind.perPage)..<min(items.count, (p + 1) * kind.perPage)])
            let firstImage = slice.first.flatMap { ($0.jpeg).flatMap { image($0) } }
            let wide = firstImage.map { $0.width > $0.height } ?? false
            let page = PrintLayout.page(kind, paper: paper, pictureIsWide: wide)
            var media = CGRect(origin: .zero, size: page)
            let info = [kCGPDFContextMediaBox as String: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary
            ctx.beginPDFPage(info)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(media)
            let slots = PrintLayout.slots(kind, page: page)
            for (i, it) in slice.enumerated() where i < slots.count {
                let s = slots[i]
                let data = enhance ? (it.enhanced ?? it.jpeg) : it.jpeg
                if let d = data, let img = image(d) {
                    let f = PrintLayout.fit(CGSize(width: img.width, height: img.height), in: s.picture, centreVertically: kind == .board)
                    ctx.draw(img, in: CGRect(x: f.minX, y: page.height - f.maxY, width: f.width, height: f.height))
                } else {
                    let r = CGRect(x: s.picture.minX, y: page.height - s.picture.maxY, width: s.picture.width, height: s.picture.height)
                    ctx.setStrokeColor(CGColor(red: 0.8, green: 0, blue: 0, alpha: 1))
                    ctx.setLineWidth(1)
                    ctx.stroke(r)
                    text(ctx, page: page, "Picture not available\n\(it.entry.name)\n\(it.problem ?? "")", in: s.picture.insetBy(dx: 8, dy: 8),
                         size: 10, color: NSColor(calibratedRed: 0.8, green: 0, blue: 0, alpha: 1), centred: true)
                }
                text(ctx, page: page, it.text, in: s.text, size: kind.fontSize, color: .black, centred: kind == .board)
            }
            if pages > 1 {
                text(ctx, page: page, "\(p + 1) / \(pages)", in: CGRect(x: PrintLayout.margin, y: page.height - PrintLayout.margin - 10,
                                                                         width: page.width - 2 * PrintLayout.margin, height: 12),
                     size: 7, color: .darkGray, centred: false, right: true)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return out as Data
    }

    /// Text in a top-left box (drawn in a flipped copy of the page's coordinates); cut at the box's end.
    static func text(_ ctx: CGContext, page: CGSize, _ s: String, in box: CGRect, size: CGFloat, color: NSColor,
                     centred: Bool, right: Bool = false) {
        if s.isEmpty || box.height <= 0 { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: page.height)
        ctx.scaleBy(x: 1, y: -1)
        let g = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        let para = NSMutableParagraphStyle()
        para.alignment = centred ? .center : (right ? .right : .left)
        para.lineBreakMode = .byWordWrapping
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: para])
        a.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }
}

// MARK: - The window

final class PrintToolWindow: NSWindowController, NSWindowDelegate {
    private static var open: [PrintToolWindow] = []

    private var items: [PrintItem]
    private let pdfView = PDFView()
    private let kindPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let textPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let paperPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let enhanceCheck = NSButton(checkboxWithTitle: "Enhance (readable on a copier)", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var printButton: NSButton!
    private var gen = 0
    private var loaded = false
    private var closed = false

    static let maxItems = 500

    static func show(_ entries: [FileEntry], title: String) {
        let list = Array(entries.prefix(maxItems))
        let w = PrintToolWindow(list.map { PrintItem($0) }, title: title)
        open.append(w)
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        if entries.count > maxItems { w.status.stringValue = "Only the first \(maxItems) of \(entries.count) pictures. " }
        w.load()
    }

    init(_ items: [PrintItem], title: String) {
        self.items = items
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 760),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        win.title = "Print: \(title) (\(items.count) picture\(items.count == 1 ? "" : "s"))"
        win.minSize = NSSize(width: 640, height: 420)
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        build()
        win.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        closed = true
        gen += 1
        PrintToolWindow.open.removeAll { $0 === self }
    }

    private var kind: PrintKind { return PrintKind.all[max(0, kindPopup.indexOfSelectedItem)] }
    private var paper: CGSize { return PrintLayout.papers[max(0, paperPopup.indexOfSelectedItem)].size }

    private func build() {
        guard let content = window?.contentView else { return }
        let d = UserDefaults.standard
        kindPopup.addItems(withTitles: PrintKind.all.map { $0.title })
        let k = PrintKind(rawValue: d.string(forKey: "print.kind") ?? "") ?? .one
        kindPopup.selectItem(at: PrintKind.all.firstIndex(of: k) ?? 0)
        paperPopup.addItems(withTitles: PrintLayout.papers.map { $0.name })
        paperPopup.selectItem(at: max(0, min(PrintLayout.papers.count - 1, d.integer(forKey: "print.paper"))))
        enhanceCheck.state = d.bool(forKey: "print.enhance") ? .on : .off
        fillTextPopup()
        for c in [kindPopup, textPopup, paperPopup] as [NSControl] { c.target = self; c.action = #selector(changed(_:)) }
        kindPopup.action = #selector(kindChanged(_:))
        enhanceCheck.target = self
        enhanceCheck.action = #selector(changed(_:))
        printButton = NSButton(title: "Print\u{2026}", target: self, action: #selector(printClicked(_:)))
        printButton.keyEquivalent = "\r"
        printButton.isEnabled = false
        let note = NSTextField(wrappingLabelWithString: "For contact sheets, layout prints and boards - not for proofs or deliverables. The text comes from a File Info preset (File Info > Customize). The Print dialog's PDF menu saves a PDF.")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        status.font = NSFont.systemFont(ofSize: 11)
        func row(_ label: String, _ v: NSView) -> NSStackView {
            let l = NSTextField(labelWithString: label)
            l.alignment = .right
            l.widthAnchor.constraint(equalToConstant: 50).isActive = true
            let r = NSStackView(views: [l, v])
            r.orientation = .horizontal
            r.spacing = 8
            return r
        }
        let side = NSStackView(views: [row("Layout:", kindPopup), row("Text:", textPopup), row("Paper:", paperPopup), enhanceCheck, printButton, status, note])
        side.orientation = .vertical
        side.alignment = .leading
        side.spacing = 10
        side.setCustomSpacing(18, after: enhanceCheck)
        for v in [kindPopup, textPopup, paperPopup] { v.widthAnchor.constraint(equalToConstant: 230).isActive = true }
        for v in [status, note] { v.widthAnchor.constraint(equalToConstant: 290).isActive = true }
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.backgroundColor = NSColor(calibratedWhite: 0.35, alpha: 1)
        for v in [side, pdfView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            side.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            side.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            side.widthAnchor.constraint(equalToConstant: 300),
            pdfView.topAnchor.constraint(equalTo: content.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: side.trailingAnchor, constant: 12),
            pdfView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
    }

    /// The File Info presets; this layout's last choice (1-up: File Info's preset; the others: File name only).
    private func fillTextPopup() {
        let names = InfoPresets.all.map { $0.name }
        textPopup.removeAllItems()
        textPopup.addItems(withTitles: names + ["No text"])
        let saved = UserDefaults.standard.string(forKey: "print.text." + kind.rawValue)
        let fallback = kind == .one ? InfoPresets.chosen("preview") : (names.contains("File name only") ? "File name only" : names.first ?? "")
        let pick = saved.flatMap { s in (names + ["No text"]).contains(s) ? s : nil } ?? fallback
        textPopup.selectItem(withTitle: pick)
    }

    private var presetText: String {
        let t = textPopup.titleOfSelectedItem ?? ""
        return t == "No text" ? "" : InfoPresets.text(t)
    }

    @objc private func kindChanged(_ sender: Any?) {
        UserDefaults.standard.set(kind.rawValue, forKey: "print.kind")
        fillTextPopup()
        if loaded { reloadText() }
    }

    @objc private func changed(_ sender: Any?) {
        let d = UserDefaults.standard
        d.set(paperPopup.indexOfSelectedItem, forKey: "print.paper")
        d.set(enhanceCheck.state == .on, forKey: "print.enhance")
        if (sender as? NSPopUpButton) === textPopup { d.set(textPopup.titleOfSelectedItem, forKey: "print.text." + kind.rawValue) }
        if !loaded { return }
        if (sender as? NSPopUpButton) === textPopup { reloadText(); return }
        render()
    }

    // MARK: Reading (background)

    /// Pictures and texts, off the main thread; a newer request drops an older one.
    private func load() {
        gen += 1
        let my = gen
        let items = self.items, k = kind, text = presetText, enhance = enhanceCheck.state == .on
        status.stringValue += "Getting the pictures\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let alive: () -> Bool = { [weak self] in self.map { $0.gen == my && !$0.closed } ?? false }
            PrintToolWindow.readTexts(items, text: text, alive: alive)
            for (i, it) in items.enumerated() {
                if !alive() { return }
                PrintToolWindow.readPicture(it, pixels: max(k.pixels, 1600), enhance: enhance)
                if i % 5 == 4 { DispatchQueue.main.async { if alive() { self?.status.stringValue = "Getting the pictures: \(i + 1) of \(items.count)\u{2026}" } } }
            }
            DispatchQueue.main.async {
                guard let s = self, alive() else { return }
                s.loaded = true
                s.render()
            }
        }
    }

    private func reloadText() {
        gen += 1
        let my = gen
        let items = self.items, text = presetText
        status.stringValue = "Reading the text\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let alive: () -> Bool = { [weak self] in self.map { $0.gen == my && !$0.closed } ?? false }
            PrintToolWindow.readTexts(items, text: text, alive: alive)
            DispatchQueue.main.async { if alive() { self?.render() } }
        }
    }

    /// Each item's text from the preset: the file's own metadata (one read for all, as File Info reads it) or
    /// the Elvis record (50 per request).
    static func readTexts(_ items: [PrintItem], text: String, alive: () -> Bool) {
        let needs = InfoTemplate.needs(text)
        let tags = needs.camera ? MetaTemplate.extraTags([text]) : []
        var recs: [String: [String: Any]] = [:]
        let drive = items.filter { !$0.isElvis }.map { $0.entry.path }
        if !drive.isEmpty && (needs.fields || needs.camera) {
            if needs.camera, let tool = App.ops.metadataTool {
                for (p, r) in tool.read(["-fast"] + tags, files: drive) { recs[p] = r }
            }
            if needs.fields && alive() {
                var current: [String: String] = [:]
                for p in drive { current[p] = MetaPlan.currentFile(for: p).file }
                let got = App.ops.readMetadataValues(Array(Set(current.values)))
                for p in drive { for (k, v) in got[current[p] ?? p] ?? [:] { recs[p, default: [:]][k] = v } }
            }
        }
        let elvis = items.filter { $0.isElvis }.map { $0.entry.path }
        if !elvis.isEmpty && (needs.fields || needs.camera) && alive() {
            if let e = ElvisCatalog.shared.fetchRecords(elvis, cancelled: { !alive() }) { Log.shared?.warn("W-PRINT-1 Elvis records: \(e)") }
            for p in elvis {
                if let md = ElvisCatalog.shared.cachedRecord(p) { recs[p] = ElvisCatalog.templateRecord(md, fields: ElvisCatalog.shared.fields) }
            }
        }
        let names = Prefs.colorClassNames
        for it in items {
            it.text = text.isEmpty ? "" : InfoTemplate.render(text, rec: recs[it.entry.path] ?? [:], path: it.displayPath, colorNames: names)
        }
    }

    static func readPicture(_ it: PrintItem, pixels: Int, enhance: Bool) {
        if it.jpeg == nil {
            if let pv = ImageMeta.preview(path: it.entry.path, maxPixels: pixels), let d = ImageMeta.jpegData(pv.image, quality: 0.82) {
                it.jpeg = d
                it.problem = nil
            } else {
                it.problem = it.isElvis ? "Elvis has no preview of it (or didn't send one)" : "no picture could be read from the file"
            }
        }
        if enhance && it.enhanced == nil, let d = it.jpeg, let img = PrintRenderer.image(d), let e = PrintEnhance.apply(img) {
            it.enhanced = ImageMeta.jpegData(e, quality: 0.82)
        }
    }

    // MARK: Pages

    private func render() {
        gen += 1
        let my = gen
        let items = self.items, k = kind, p = paper, enhance = enhanceCheck.state == .on
        printButton.isEnabled = false
        status.stringValue = "Making the pages\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if enhance { for it in items { PrintToolWindow.readPicture(it, pixels: max(k.pixels, 1600), enhance: true) } }
            let data = PrintRenderer.pdf(items, kind: k, paper: p, enhance: enhance)
            DispatchQueue.main.async {
                guard let s = self, s.gen == my, !s.closed else { return }
                guard let d = data, let doc = PDFDocument(data: d) else {
                    s.status.stringValue = "The pages could not be made."
                    return
                }
                s.pdfView.document = doc
                let missing = items.filter { $0.jpeg == nil }.count
                s.status.stringValue = "\(doc.pageCount) page\(doc.pageCount == 1 ? "" : "s")"
                    + (missing > 0 ? " - \(missing) picture\(missing == 1 ? "" : "s") not available (marked in red)" : "")
                s.printButton.isEnabled = true
            }
        }
    }

    @objc private func printClicked(_ sender: Any?) {
        guard let doc = pdfView.document, let w = window else { return }
        let missing = items.filter { $0.jpeg == nil }
        if !missing.isEmpty {
            let a = NSAlert()
            a.messageText = "\(missing.count) picture\(missing.count == 1 ? " is" : "s are") not available"
            a.informativeText = missing.prefix(8).map { "\($0.entry.name): \($0.problem ?? "")" }.joined(separator: "\n")
                + (missing.count > 8 ? "\n\u{2026}" : "") + "\n\nTheir places are marked \u{201C}Picture not available\u{201D} in red. Print anyway?"
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Print Anyway")
            if a.runModal() != .alertSecondButtonReturn { return }
        }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        guard let op = doc.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else { return }
        op.jobTitle = window?.title ?? "PhotoLab Print"
        App.log.info("Print: \(items.count) pictures, layout \(kind.rawValue), \(doc.pageCount) pages, enhance \(enhanceCheck.state == .on)")
        op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
    }
}

// MARK: - The pane side

extension BrowserPane {
    /// File > Print (Cmd-P): the selected pictures, or all shown; on drives and in Elvis.
    @objc func printPictures(_ sender: Any?) {
        func printable(_ e: FileEntry) -> Bool {
            guard e.kind == .file else { return false }
            if ElvisCatalog.isElvis(e.path) {
                guard let r = ElvisCatalog.shared.ref(e.path), r.kind == .asset else { return false }
                return !r.previewURL.isEmpty || r.hasThumbnail
            }
            return PhotoFormats.isImage(e.name) && !PhotoFormats.isSidecar(e.name)
        }
        var pics = list.selectedRowEntries().filter(printable)
        if pics.isEmpty { pics = (viewMode == "list" ? list.shownRootEntries : grid.entries).filter(printable) }
        if pics.isEmpty {
            showMessage("Nothing to print", "Select pictures (or open a folder with pictures), then choose Print.", style: .informational)
            return
        }
        let title = list.resultsMode ? "Search results" : (ElvisCatalog.isElvis(currentPath) ? ElvisCatalog.shared.title(currentPath) : Paths.lastComponent(currentPath))
        PrintToolWindow.show(pics, title: title)
    }
}
