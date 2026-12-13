// IBModel.swift - InstaBinder: a binder's pages, Outs and settings; the changes made to them (drops, moves,
// break-ups); the working file's JSON (docs/INSTABINDER.md sections 2-5, 7). Foundation + CoreGraphics only.

import Foundation
import CoreGraphics

enum IBStyle: String {
    case regular, bold, italic, boldItalic
    static let all: [IBStyle] = [.regular, .bold, .italic, .boldItalic]
    var title: String {
        switch self {
        case .regular: return "Regular"
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .boldItalic: return "Bold Italic"
        }
    }
    var bold: Bool { return self == .bold || self == .boldItalic }
    var italic: Bool { return self == .italic || self == .boldItalic }
}

enum IBAlign: String {
    case center, left, right
    static let all: [IBAlign] = [.center, .left, .right]
    var title: String { return rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

func ibNumber(_ v: Any?) -> CGFloat? {
    if let n = v as? NSNumber { return CGFloat(n.doubleValue) }
    if let d = v as? Double { return CGFloat(d) }
    return nil
}

func ibBool(_ v: Any?, _ fallback: Bool) -> Bool {
    if let b = v as? Bool { return b }
    if let n = v as? NSNumber { return n.boolValue }
    return fallback
}

func ibNewID() -> String {
    return String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
}

/// A binder's settings (saved with it; presets hold them too). Points.
struct IBSettings: Equatable {
    var globalCaption = "{filename}"
    /// alpha.165 (user): the caption preset chosen ("" = the caption as typed) and a copy of its steps, worked out
    /// per page after the global caption's variables (IBCaptionPresets.swift).
    var captionPreset = ""
    var captionSteps: [IBCaptionStep] = []
    var fontFamily = "Minion Pro"
    var fontSize: CGFloat = 12
    var fontStyle = IBStyle.regular
    var gap: CGFloat = 9                // 1/8 in
    var margin: CGFloat = 9
    var captionDepth: CGFloat = 36
    var holePunch = true                // 1/2 in along the top long edge
    var rotateVerticals = true
    var singleFill = false              // single pictures fit
    var multiFill = true                // pictures of multi-picture pages fill their cells
    // Export (release 2): what is made and with which PDF presets
    var pdfPreset = "[High Quality Print]"
    var viewPreset = "[Smallest File Size]"
    var makeIndd = true
    var makeIdml = true
    var makePdf = true
    var makeView = true

    var json: [String: Any] {
        return ["globalCaption": globalCaption, "captionPreset": captionPreset, "captionSteps": IBCaptionStep.encode(captionSteps),
                "fontFamily": fontFamily, "fontSize": Double(fontSize), "fontStyle": fontStyle.rawValue,
                "gap": Double(gap), "margin": Double(margin), "captionDepth": Double(captionDepth), "holePunch": holePunch,
                "rotateVerticals": rotateVerticals, "singleFill": singleFill, "multiFill": multiFill,
                "pdfPreset": pdfPreset, "viewPreset": viewPreset, "makeIndd": makeIndd, "makeIdml": makeIdml, "makePdf": makePdf, "makeView": makeView]
    }

    init() {}

    init(json j: [String: Any]) {
        if let v = j["globalCaption"] as? String { globalCaption = v }
        captionPreset = j["captionPreset"] as? String ?? ""
        captionSteps = IBCaptionStep.decode(j["captionSteps"])
        if let v = j["fontFamily"] as? String, !v.isEmpty { fontFamily = v }
        if let v = ibNumber(j["fontSize"]), v >= 4, v <= 72 { fontSize = v }
        if let v = (j["fontStyle"] as? String).flatMap(IBStyle.init(rawValue:)) { fontStyle = v }
        if let v = ibNumber(j["gap"]), v >= 0, v <= 144 { gap = v }
        if let v = ibNumber(j["margin"]), v >= 0, v <= 144 { margin = v }
        if let v = ibNumber(j["captionDepth"]), v >= 0, v <= 144 { captionDepth = v }
        holePunch = ibBool(j["holePunch"], holePunch)
        rotateVerticals = ibBool(j["rotateVerticals"], rotateVerticals)
        singleFill = ibBool(j["singleFill"], singleFill)
        multiFill = ibBool(j["multiFill"], multiFill)
        if let v = j["pdfPreset"] as? String, !v.isEmpty { pdfPreset = v }
        if let v = j["viewPreset"] as? String, !v.isEmpty { viewPreset = v }
        makeIndd = ibBool(j["makeIndd"], makeIndd)
        makeIdml = ibBool(j["makeIdml"], makeIdml)
        makePdf = ibBool(j["makePdf"], makePdf)
        makeView = ibBool(j["makeView"], makeView)
    }

    var spec: IBPageSpec {
        var s = IBPageSpec()
        s.margin = margin
        s.captionDepth = captionDepth
        s.gap = gap
        s.holePunch = holePunch
        s.rotateVerticals = rotateVerticals
        return s
    }
}

func ibRectJSON(_ r: CGRect) -> [Double] { return [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)] }
func ibRect(_ v: Any?) -> CGRect? {
    guard let a = v as? [Any], a.count == 4 else { return nil }
    let n = a.compactMap { ibNumber($0) }
    guard n.count == 4, n[2] > 0, n[3] > 0 else { return nil }
    return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
}

/// A picture's crop (release 3, the crop tool). On a one-picture page: the crop box over the picture (fractions
/// of the picture as turned) and the picture's size behind it (1 = 100 %, scaled about the picture's centre).
/// On a multi-picture page: the picture's frame and where the whole picture lies, both in page points.
enum IBCrop: Equatable {
    case single(box: CGRect, scale: CGFloat)
    case multi(frame: CGRect, image: CGRect)

    /// The part of the picture that shows (fractions of the picture as turned): the box seen through the scale.
    static func region(box b: CGRect, scale: CGFloat) -> CGRect {
        let k = scale > 0.01 ? scale : 1
        return CGRect(x: 0.5 + (b.minX - 0.5) / k, y: 0.5 + (b.minY - 0.5) / k, width: b.width / k, height: b.height / k)
    }

    var json: [String: Any] {
        switch self {
        case .single(let b, let k): return ["kind": "single", "box": ibRectJSON(b), "scale": Double(k)]
        case .multi(let f, let i): return ["kind": "multi", "frame": ibRectJSON(f), "image": ibRectJSON(i)]
        }
    }

    init?(json j: [String: Any]) {
        if (j["kind"] as? String) == "multi" {
            guard let f = ibRect(j["frame"]), let i = ibRect(j["image"]) else { return nil }
            self = .multi(frame: f, image: i)
        } else {
            guard let b = ibRect(j["box"]) else { return nil }
            let k = ibNumber(j["scale"]) ?? 1
            self = .single(box: b, scale: k > 0.01 ? k : 1)
        }
    }
}

/// A custom layout as a page uses it (release 5): a copy of the layout's slots and caption boxes (page
/// points), so the page keeps its shape even if the layout leaves this Mac's library; the layout's own
/// IDML (decorations, its frames) is in the library under `id`.
struct IBCustomRef: Equatable {
    var id: String
    var name: String
    var width: CGFloat
    var height: CGFloat
    var slots: [CGRect]
    var caption: CGRect?            // the global caption (and the custom one, when there is no custom box)
    var customCaption: CGRect?
    /// alpha.115: each slot's shape as the layout has it ("rect", "oval", "polygon") and a polygon's corners
    /// (page points) - for drawing only; InDesign keeps the real shapes.
    var shapes: [String] = []
    var paths: [[CGPoint]] = []
    /// alpha.117: "custom caption 1", "custom caption 2"... boxes, by number (index 0 = 1; .zero where a number is
    /// missing). Each page has its own text, alignment and style for each.
    var numbered: [CGRect] = []

    var json: [String: Any] {
        var j: [String: Any] = ["id": id, "name": name, "width": Double(width), "height": Double(height), "slots": slots.map { ibRectJSON($0) }]
        if let c = caption { j["caption"] = ibRectJSON(c) }
        if let c = customCaption { j["customCaption"] = ibRectJSON(c) }
        if !shapes.isEmpty { j["shapes"] = shapes }
        if !paths.isEmpty { j["paths"] = paths.map { $0.map { [Double($0.x), Double($0.y)] } } }
        if !numbered.isEmpty { j["numbered"] = numbered.map { $0 == .zero ? [0.0, 0.0, 0.0, 0.0] : ibRectJSON($0) } }
        return j
    }

    /// alpha.136 (user: "spaces replaced with %"): InDesign gave the file name URI-encoded ("My%20Layout"); layouts
    /// imported before are shown decoded. A name with a % that is not an encoding ("50% Grid") stays as it is.
    static func readable(_ s: String) -> String {
        guard s.contains("%"), let d = s.removingPercentEncoding, !d.isEmpty else { return s }
        return d
    }

    init(id: String, name: String, width: CGFloat, height: CGFloat, slots: [CGRect], caption: CGRect?, customCaption: CGRect?) {
        self.id = id; self.name = name; self.width = width; self.height = height; self.slots = slots
        self.caption = caption; self.customCaption = customCaption
    }

    init?(json j: [String: Any]) {
        guard let i = j["id"] as? String, !i.isEmpty, let w = ibNumber(j["width"]), let h = ibNumber(j["height"]) else { return nil }
        let sl = (j["slots"] as? [Any] ?? []).compactMap { ibRect($0) }
        guard !sl.isEmpty else { return nil }
        id = i; name = IBCustomRef.readable(j["name"] as? String ?? i); width = w; height = h; slots = sl
        caption = ibRect(j["caption"]); customCaption = ibRect(j["customCaption"])
        shapes = (j["shapes"] as? [String]) ?? []
        numbered = (j["numbered"] as? [Any] ?? []).map { ibRect($0) ?? .zero }
        paths = (j["paths"] as? [Any] ?? []).map { poly in
            (poly as? [Any] ?? []).compactMap { pt -> CGPoint? in
                guard let a = pt as? [Any], a.count == 2, let x = ibNumber(a[0]), let y = ibNumber(a[1]) else { return nil }
                return CGPoint(x: x, y: y)
            }
        }
    }

    func shape(_ k: Int) -> String { return k < shapes.count ? shapes[k] : "rect" }
    func path(_ k: Int) -> [CGPoint] { return k < paths.count ? paths[k] : [] }

    /// The binder's page size (US Letter landscape) within a point.
    var fitsBinder: Bool { return abs(width - 792) < 1 && abs(height - 612) < 1 }
}

/// One page: its pictures (paths, in cell order), how they are arranged, its captions.
struct IBPage: Equatable {
    var id = ibNewID()
    var layout = IBLayout.one
    var images: [String] = []
    var fit = ""                         // "" as the binder's settings, "fit", "fill"
    var overrideGlobal = false
    var global = ""                      // this page's own global caption (when overrideGlobal)
    var custom = ""
    var customNewLine = true
    var customAlign = IBAlign.center
    var customStyle = IBStyle.regular
    /// Crops by picture (the crop tool). Changing the page's pictures or layout drops them.
    var crops: [String: IBCrop] = [:]
    /// A custom layout page (release 5): the layout, and the picture in each of its slots ("" = empty).
    /// `images` is then the filled slots in slot order.
    var customRef: IBCustomRef?
    var cslots: [String] = []
    /// alpha.117: the numbered custom captions of a custom layout page (one per numbered box).
    var customs: [IBCustomText] = []
    /// alpha.128 (user): "each photo has a custom caption" - multi-picture pages only; the texts by picture
    /// (so they go where the picture goes), in the custom caption's alignment and style, under each picture.
    var shotCaptions = false
    var shots: [String: String] = [:]

    /// Can this page have a caption per photo? (Two pictures or more, not a custom layout, not a marker.)
    var canShotCaption: Bool { return !isCustom && !isMarker && images.count > 1 }
    var hasShotCaptions: Bool { return shotCaptions && canShotCaption }
    /// alpha.117: a marker page (no pictures; never exported, not counted).
    var marker: IBMarker?
    /// alpha.117: the page's own caption texts as the spelling checker last passed them (clean while equal).
    var spellChecked: String?

    var isMarker: Bool { return marker != nil }

    /// The text the spelling checker reads on this page (its own global caption, custom and numbered captions).
    var spellText: String {
        return [overrideGlobal ? global : "", custom].joined(separator: "\n") + customs.map { "\n" + $0.text }.joined()
            + (hasShotCaptions ? images.map { "\n" + (shots[$0] ?? "") }.joined() : "")
    }

    var spellClean: Bool { return spellChecked == spellText || spellText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init(marker m: IBMarker) { marker = m }

    var isCustom: Bool { return customRef != nil }

    /// A custom layout page with its slots empty.
    init(custom ref: IBCustomRef) {
        customRef = ref
        cslots = Array(repeating: "", count: ref.slots.count)
        customs = Array(repeating: IBCustomText(), count: ref.numbered.count)
        images = []
    }

    /// The slot a picture of a custom page is in.
    func slot(of path: String) -> Int? { return cslots.firstIndex(of: path) }

    mutating func syncImages() {
        if isCustom {
            images = cslots.filter { !$0.isEmpty }
            let keep = Set(images)
            for k in Array(crops.keys) where !keep.contains(k) { crops.removeValue(forKey: k) }
        }
    }

    init(image: String) { images = [image] }
    init() {}

    func fills(_ s: IBSettings) -> Bool {
        if fit == "fill" { return true }
        if fit == "fit" { return false }
        return images.count > 1 ? s.multiFill : s.singleFill
    }

    var json: [String: Any] {
        return ["id": id, "layout": layout.rawValue, "images": images, "fit": fit, "override": overrideGlobal, "global": global,
                "custom": custom, "customNewLine": customNewLine, "customAlign": customAlign.rawValue, "customStyle": customStyle.rawValue,
                "crops": crops.mapValues { $0.json }, "customLayout": customRef.map { $0.json as Any } ?? NSNull(), "cslots": cslots,
                "customs": customs.map { $0.json }, "shotCaptions": shotCaptions, "shots": shots, "marker": marker.map { $0.json as Any } ?? NSNull(), "spellChecked": spellChecked.map { $0 as Any } ?? NSNull()]
    }

    init?(json j: [String: Any]) {
        if let cj = j["customLayout"] as? [String: Any], let ref = IBCustomRef(json: cj) {
            customRef = ref
            var sl = (j["cslots"] as? [String] ?? []).prefix(ref.slots.count).map { $0 }
            while sl.count < ref.slots.count { sl.append("") }
            cslots = sl
        }
        marker = IBMarker(json: j["marker"] as? [String: Any])
        customs = (j["customs"] as? [[String: Any]] ?? []).map { IBCustomText(json: $0) }
        shotCaptions = ibBool(j["shotCaptions"], false)
        shots = (j["shots"] as? [String: String]) ?? [:]
        if let ref = customRef {
            while customs.count < ref.numbered.count { customs.append(IBCustomText()) }
            if customs.count > ref.numbered.count { customs = Array(customs.prefix(ref.numbered.count)) }
        }
        spellChecked = j["spellChecked"] as? String
        let imgs = j["images"] as? [String] ?? []
        guard customRef != nil || marker != nil || (!imgs.isEmpty && imgs.count <= 4) else { return nil }
        if let i = j["id"] as? String, !i.isEmpty { id = i }
        images = imgs
        let l = (j["layout"] as? String).flatMap(IBLayout.init(rawValue:)) ?? IBLayout.defaultFor(count: imgs.count)
        layout = l.count == imgs.count ? l : IBLayout.defaultFor(count: imgs.count)
        let f = j["fit"] as? String ?? ""
        fit = f == "fit" || f == "fill" ? f : ""
        overrideGlobal = ibBool(j["override"], false)
        global = j["global"] as? String ?? ""
        custom = j["custom"] as? String ?? ""
        customNewLine = ibBool(j["customNewLine"], true)
        customAlign = (j["customAlign"] as? String).flatMap(IBAlign.init(rawValue:)) ?? .center
        customStyle = (j["customStyle"] as? String).flatMap(IBStyle.init(rawValue:)) ?? .regular
        if customRef != nil { layout = .one; syncImages() }
        let custom = customRef != nil
        for (k, v) in j["crops"] as? [String: Any] ?? [:] {
            guard images.contains(k), let d = v as? [String: Any], let c = IBCrop(json: d) else { continue }
            if case .single = c, custom || images.count != 1 { continue }
            if case .multi = c, !custom && images.count == 1 { continue }
            crops[k] = c
        }
    }
}

enum IBList { case main, outs }

/// What is dragged inside InstaBinder.
enum IBPayload: Equatable {
    case pages([String])                 // page ids, in order
    case image(page: String, index: Int) // one picture of a multi-picture page
    case fresh(String)                   // alpha.117: a new placeholder from the sidebar (its path)
}

/// The pages and Outs of a binder: every change to them, as plain operations (self-tested).
struct IBState: Equatable {
    var pages: [IBPage] = []
    var outs: [IBPage] = []
    /// Quarter turns clockwise by picture (the crop tool's Rotate), kept wherever the picture goes.
    var turns: [String: Int] = [:]
    /// alpha.117: highlighted pictures, kept wherever the picture goes.
    var highlights: [String: IBHighlight] = [:]
    /// alpha.117: the global caption as the spelling checker last passed it.
    var globalSpellChecked: String?

    /// A page's number in the exported binder (markers are not counted; 0 for a marker or a page in Outs).
    func pageNumber(_ id: String) -> Int {
        var n = 0
        for p in pages where !p.isMarker {
            n += 1
            if p.id == id { return n }
        }
        return 0
    }

    var pageCount: Int { return pages.filter { !$0.isMarker }.count }

    func turn(_ path: String) -> Int { return ((turns[path] ?? 0) % 4 + 4) % 4 }

    func list(_ l: IBList) -> [IBPage] { return l == .main ? pages : outs }

    func find(_ id: String) -> (list: IBList, index: Int)? {
        if let i = pages.firstIndex(where: { $0.id == id }) { return (.main, i) }
        if let i = outs.firstIndex(where: { $0.id == id }) { return (.outs, i) }
        return nil
    }

    func page(_ id: String) -> IBPage? {
        guard let f = find(id) else { return nil }
        return list(f.list)[f.index]
    }

    private mutating func set(_ l: IBList, _ a: [IBPage]) { if l == .main { pages = a } else { outs = a } }

    mutating func update(_ id: String, _ f: (inout IBPage) -> Void) {
        guard let w = find(id) else { return }
        var a = list(w.list)
        f(&a[w.index])
        set(w.list, a)
    }

    /// Every picture in the binder (pages and Outs).
    /// (Placeholders are not files: not among them.)
    var allImages: Set<String> { return Set((pages.flatMap { $0.images } + outs.flatMap { $0.images }).filter { !IBPlaceholder.isPlaceholder($0) }) }

    /// New pages (one picture each) inserted at `index` of `l`.
    mutating func insert(_ new: [IBPage], into l: IBList, at index: Int) {
        var a = list(l)
        a.insert(contentsOf: new, at: min(max(index, 0), a.count))
        set(l, a)
    }

    /// Pages moved to `index` of `l` (from either list), keeping their order; `index` counts in `l` as it is
    /// before the move.
    mutating func move(_ ids: [String], to l: IBList, at index: Int) {
        let want = Set(ids)
        let moving = pages.filter { want.contains($0.id) } + outs.filter { want.contains($0.id) }
        if moving.isEmpty { return }
        let before = list(l).prefix(min(max(index, 0), list(l).count)).filter { want.contains($0.id) }.count
        pages.removeAll { want.contains($0.id) }
        outs.removeAll { want.contains($0.id) }
        insert(moving, into: l, at: index - before)
    }

    /// One picture taken out of a multi-picture page (which lays itself out again); its new page.
    mutating func takeOut(page id: String, index: Int) -> IBPage? {
        guard let p = page(id), p.images.count >= (p.isCustom ? 1 : 2), index >= 0, index < p.images.count else { return nil }
        let img = p.images[index]
        removeImage(page: id, index: index)
        return IBPage(image: img)
    }

    /// A picture leaves a page: a custom page's slot is emptied; any other page lays itself out again.
    mutating func removeImage(page id: String, index: Int) {
        update(id) { q in
            guard index >= 0, index < q.images.count else { return }
            if q.isCustom {
                if let k = q.slot(of: q.images[index]) { q.cslots[k] = "" }
                q.syncImages()
                return
            }
            let r = IBDrop.removing(q.layout, q.images, at: index)
            q.layout = r.layout
            q.images = r.items
            q.crops = [:]
        }
    }

    /// alpha.118 (user): Delete. Markers and pages of nothing but placeholders are removed (there is nothing to
    /// keep); placeholders leave the other pages, which go to Outs as before. In Outs only those can be deleted
    /// (pictures in Outs stay). Dragging a placeholder into Outs still keeps it. Returns (removed, moved to Outs).
    @discardableResult
    mutating func delete(_ ids: [String], from l: IBList) -> (removed: Int, toOuts: Int) {
        let src = list(l)
        let want = Set(ids)
        var gone = Set<String>(), keep: [String] = []
        for p in src where want.contains(p.id) {
            let onlyPlaceholders = !p.isCustom && !p.images.isEmpty && p.images.allSatisfy { IBPlaceholder.isPlaceholder($0) }
            if p.isMarker || onlyPlaceholders { gone.insert(p.id); continue }
            if l == .main { keep.append(p.id) }
        }
        set(l, src.filter { !gone.contains($0.id) })
        for id in keep {
            guard let p = page(id) else { continue }
            for k in p.images.indices.reversed() where IBPlaceholder.isPlaceholder(p.images[k]) { removeImage(page: id, index: k) }
        }
        if !keep.isEmpty { move(keep, to: .outs, at: outs.count) }
        return (gone.count, keep.count)
    }

    /// A picture of a multi-picture page moved out to its own page at `index` of `l`.
    mutating func moveImage(page id: String, index: Int, to l: IBList, at at: Int) {
        guard let new = takeOut(page: id, index: index) else { return }
        insert([new], into: l, at: at)
    }

    /// Each picture of a page becomes its own page, in place (the first keeps the page's captions).
    mutating func breakUp(_ id: String) {
        guard let w = find(id) else { return }
        var a = list(w.list)
        let p = a[w.index]
        if p.isCustom {
            guard !p.images.isEmpty else { return }
            var emptied = p
            emptied.cslots = emptied.cslots.map { _ in "" }
            emptied.syncImages()
            a[w.index] = emptied
            a.insert(contentsOf: p.images.map { IBPage(image: $0) }, at: w.index + 1)
            set(w.list, a)
            return
        }
        guard p.images.count > 1 else { return }
        var singles: [IBPage] = []
        for (i, img) in p.images.enumerated() {
            var s = IBPage(image: img)
            if i == 0 { s.id = p.id; s.custom = p.custom; s.customNewLine = p.customNewLine; s.customAlign = p.customAlign
                s.customStyle = p.customStyle; s.overrideGlobal = p.overrideGlobal; s.global = p.global }
            singles.append(s)
        }
        a.replaceSubrange(w.index...w.index, with: singles)
        set(w.list, a)
    }

    /// Pictures that moved: every page, Outs, crops and turns follow (Relink).
    mutating func relink(_ map: [String: String]) {
        if map.isEmpty { return }
        func fix(_ p: inout IBPage) {
            p.images = p.images.map { map[$0] ?? $0 }
            p.cslots = p.cslots.map { map[$0] ?? $0 }
            var c: [String: IBCrop] = [:]
            for (k, v) in p.crops { c[map[k] ?? k] = v }
            p.crops = c
        }
        for i in pages.indices { fix(&pages[i]) }
        for i in outs.indices { fix(&outs[i]) }
        var t: [String: Int] = [:]
        for (k, v) in turns { t[map[k] ?? k] = v }
        turns = t
        var h: [String: IBHighlight] = [:]
        for (k, v) in highlights { h[map[k] ?? k] = v }
        highlights = h
    }

    /// Can `payload` be dropped on a zone of page `target`? (One picture: a one-picture page, or a picture
    /// of a multi-picture page; never onto itself.)
    func canDropOnPage(_ payload: IBPayload, target: String) -> Bool {
        guard let t = page(target), !t.isMarker else { return false }
        if !t.isCustom && !(t.images.count >= 1 && t.images.count <= 4) { return false }
        switch payload {
        case .fresh:
            return true
        case .pages(let ids):
            guard ids.count == 1, ids[0] != target, let p = page(ids[0]) else { return false }
            return p.images.count == 1
        case .image(page: let pid, index: _):
            return pid != target && page(pid) != nil
        }
    }

    /// A picture dropped on page `target`'s zone. The page that gave it up goes (a page) or lays itself out
    /// again (a picture of a multi-picture page); a 4-up's replaced picture becomes its own page right after.
    /// Returns the index of the new picture on the page, or nil when nothing changed.
    @discardableResult
    mutating func drop(_ payload: IBPayload, onto target: String, zone: IBZone) -> Int? {
        guard canDropOnPage(payload, target: target) else { return nil }
        var incoming = ""
        var carried: IBPage? = nil
        switch payload {
        case .pages(let ids):
            guard let p = page(ids[0]) else { return nil }
            incoming = p.images[0]
            carried = p
            pages.removeAll { $0.id == p.id }
            outs.removeAll { $0.id == p.id }
        case .image(page: let pid, index: let idx):
            guard let p = page(pid), idx >= 0, idx < p.images.count else { return nil }
            incoming = p.images[idx]
            removeImage(page: pid, index: idx)
        case .fresh(let path):
            incoming = path
        }
        guard let w = find(target) else { return nil }
        var a = list(w.list)
        var t = a[w.index]
        if case .replace(let k) = zone, k >= 0, k < t.images.count {
            // alpha.117: a placeholder or a highlighted picture replaced in its place; a replaced real picture goes to
            // Outs (nothing lost), a placeholder just goes; the highlight goes with the picture it was on
            let old = t.images[k]
            if t.isCustom, let sl = t.slot(of: old) { t.cslots[sl] = incoming; t.syncImages() } else { t.images[k] = incoming }
            t.crops.removeValue(forKey: old)
            highlights.removeValue(forKey: old)
            a[w.index] = t
            set(w.list, a)
            if !IBPlaceholder.isPlaceholder(old) { outs.append(IBPage(image: old)) }
            return t.images.firstIndex(of: incoming)
        }
        if t.isCustom {
            // a custom layout's slot: the picture goes in (filling it); a picture that was there gets its own page
            guard case .slot(let k) = zone, k >= 0, k < t.cslots.count else { return nil }
            let old = t.cslots[k]
            t.cslots[k] = incoming
            t.crops.removeValue(forKey: old)
            t.syncImages()
            if t.custom.isEmpty, let c = carried, !c.custom.isEmpty {
                t.custom = c.custom; t.customNewLine = c.customNewLine; t.customAlign = c.customAlign; t.customStyle = c.customStyle
            }
            a[w.index] = t
            if !old.isEmpty { a.insert(IBPage(image: old), at: w.index + 1) }
            set(w.list, a)
            return t.images.firstIndex(of: incoming)
        }
        let r = IBDrop.apply(t.layout, t.images, zone, incoming)
        t.layout = r.layout
        t.images = r.items
        t.crops = [:]
        if t.custom.isEmpty, let c = carried, !c.custom.isEmpty {
            t.custom = c.custom; t.customNewLine = c.customNewLine; t.customAlign = c.customAlign; t.customStyle = c.customStyle
        }
        a[w.index] = t
        if let spill = r.spill { a.insert(IBPage(image: spill), at: w.index + 1) }
        set(w.list, a)
        return r.newIndex
    }
}

/// A binder as the working file holds it.
struct IBBinderFile {
    static let format = 1
    var name = ""
    var settings = IBSettings()
    var state = IBState()
    var aspects: [String: CGFloat] = [:]
    var exportName = ""                  // the File Name field ("" = asked when exporting)
    var exportFolder = ""                // the Export Location field ("" = asked when exporting)
    /// alpha.120 (shared binders): a stamp of every save (a save this Mac never heard of means another Mac
    /// wrote the file: InstaBinder then stops writing it), and the Mac that is writing it ({id, name, at}).
    var saveID = ""
    var editing: [String: Any]?
    /// alpha.133: Live Binder's set-up and the PDFs it exported, by page ({config, records}); not shared between Macs.
    var live: [String: Any]?

    /// What is shared and merged between Macs (no save stamp, no "editing").
    var content: [String: Any] {
        var asp: [String: Any] = [:]
        for (k, v) in aspects { asp[k] = Double(v) }
        return ["instabinder": IBBinderFile.format, "name": name, "settings": settings.json,
                "pages": state.pages.map { $0.json }, "outs": state.outs.map { $0.json }, "aspects": asp,
                "exportName": exportName, "exportFolder": exportFolder, "turns": state.turns,
                "highlights": state.highlights.mapValues { $0.json }, "globalSpellChecked": state.globalSpellChecked.map { $0 as Any } ?? NSNull()]
    }

    func data() -> Data? {
        var j = content
        if !saveID.isEmpty { j["saveID"] = saveID }
        if let e = editing { j["editing"] = e }
        if let l = live { j["live"] = l }
        return try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys])
    }

    /// nil: not a working file this InstaBinder reads (another program's, or a newer format).
    static func read(_ d: Data) -> IBBinderFile? {
        guard let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] else { return nil }
        return IBBinderFile(json: j)
    }

    init() {}

    init?(json j: [String: Any]) {
        guard let v = (j["instabinder"] as? NSNumber)?.intValue, v >= 1, v <= IBBinderFile.format else { return nil }
        name = j["name"] as? String ?? ""
        settings = IBSettings(json: j["settings"] as? [String: Any] ?? [:])
        state.pages = (j["pages"] as? [[String: Any]] ?? []).compactMap { IBPage(json: $0) }
        state.outs = (j["outs"] as? [[String: Any]] ?? []).compactMap { IBPage(json: $0) }
        for (k, v) in j["aspects"] as? [String: Any] ?? [:] { if let n = ibNumber(v), n > 0 { aspects[k] = n } }
        for (k, v) in j["turns"] as? [String: Any] ?? [:] { if let n = (v as? NSNumber)?.intValue, n % 4 != 0 { state.turns[k] = ((n % 4) + 4) % 4 } }
        for (k, v) in j["highlights"] as? [String: Any] ?? [:] { if let h = IBHighlight(json: v as? [String: Any]) { state.highlights[k] = h } }
        state.globalSpellChecked = j["globalSpellChecked"] as? String
        exportName = j["exportName"] as? String ?? ""
        exportFolder = j["exportFolder"] as? String ?? ""
        saveID = j["saveID"] as? String ?? ""
        editing = j["editing"] as? [String: Any]
        live = j["live"] as? [String: Any]
        // a page in both lists (two Macs moved it at once): it stays in the binder
        let inBinder = Set(state.pages.map { $0.id })
        state.outs.removeAll { inBinder.contains($0.id) }
    }

    /// Every path in it (pictures, their crops, turns, highlights and shapes, the export location).
    var paths: Set<String> {
        var s = Set((state.pages + state.outs).flatMap { $0.images + $0.cslots + Array($0.crops.keys) })
        s.formUnion(state.turns.keys); s.formUnion(state.highlights.keys); s.formUnion(aspects.keys)
        if !exportFolder.isEmpty { s.insert(exportFolder) }
        s.remove("")
        return s.filter { !IBPlaceholder.isPlaceholder($0) }
    }

    /// The same binder with its paths replaced (`map`; others kept).
    mutating func mapPaths(_ map: [String: String]) {
        if map.isEmpty { return }
        state.relink(map)
        var a: [String: CGFloat] = [:]
        for (k, v) in aspects { a[map[k] ?? k] = v }
        aspects = a
        exportFolder = map[exportFolder] ?? exportFolder
    }
}

// MARK: - Captions (the text; the grid draws it with the binder's fonts)

enum IBCaptions {
    /// InstaBinder's own variables, worked out for a page: {filename} {filenamebase} {shot} {jobname} {page}
    /// {pages}. A page with several pictures: the name is the part their names share, without the shots.
    /// Everything else ({headline}, {datesort}...) is left for PhotoLab (host.template.render).
    /// alpha.165: `wrap` changes each value as it goes in (a caption step's regular expression takes it literally).
    static func own(_ template: String, page: IBPage, number: Int, total: Int, wrap: ((String) -> String)? = nil) -> String {
        if !template.contains("{") { return template }
        let names = page.images.map { IBPlaceholder.displayName($0) }     // a placeholder: its text
        let multi = names.count > 1
        let common = multi ? IBNames.commonName(names) : ""
        let first = names.first ?? ""
        let values: [(String, String)] = [
            ("{filename}", multi ? common : first),
            ("{filenamebase}", multi ? common : (first as NSString).deletingPathExtension),
            ("{shot}", multi ? "" : IBNames.shot(first)),
            ("{jobname}", multi ? common : IBNames.jobName(first)),
            ("{pages}", String(total)),
            ("{page}", String(number)),
        ]
        var t = template
        for (k, v) in values { t = t.replacingOccurrences(of: k, with: wrap.map { $0(v) } ?? v, options: [.caseInsensitive]) }
        return t
    }

    /// alpha.165: the binder's caption steps for a page - InstaBinder's own variables worked out in them (taken
    /// literally in a regular expression); PhotoLab's are worked out by PhotoLab. A page with its own global caption
    /// (Override) has none: its text is exactly as typed.
    static func steps(_ page: IBPage, _ s: IBSettings, number: Int, total: Int) -> [IBCaptionStep] {
        if page.overrideGlobal || s.captionSteps.isEmpty { return [] }
        return s.captionSteps.map { st in
            var o = st
            o.find = own(st.find, page: page, number: number, total: total,
                         wrap: st.regex ? { NSRegularExpression.escapedPattern(for: $0) } : nil)
            o.replace = own(st.replace, page: page, number: number, total: total,
                            wrap: st.regex ? { NSRegularExpression.escapedTemplate(for: $0) } : nil)
            return o
        }
    }

    /// The steps as text (a cache key).
    static func stepsKey(_ steps: [IBCaptionStep]) -> String {
        if steps.isEmpty { return "" }
        guard let d = try? JSONSerialization.data(withJSONObject: IBCaptionStep.encode(steps), options: [.sortedKeys]) else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    /// The template a page uses for its global caption.
    static func globalTemplate(_ page: IBPage, _ s: IBSettings) -> String {
        return page.overrideGlobal ? page.global : s.globalCaption
    }

    static func hasToken(_ s: String) -> Bool { return s.contains("{") && s.contains("}") }
}

// MARK: - Search (the grid's search bar) and spelling (alpha.115)

enum IBSearch {
    /// A page matches when any of its pictures' names or its own caption text holds `query` (any capitals).
    static func matches(_ page: IBPage, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty || page.isMarker { return false }        // markers are not pages of the binder (user, alpha.117)
        for t in page.customs.map({ $0.text }) where t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        if page.hasShotCaptions {
            for t in page.shots.values where t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        }
        for img in page.images where IBPlaceholder.displayName(img).range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        for t in [page.overrideGlobal ? page.global : "", page.custom] where t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        return false
    }

    /// The next (or previous) matching page after `from` (index; -1 = before the first), going round.
    static func next(_ pages: [IBPage], _ query: String, from: Int, forward: Bool) -> Int? {
        let hits = pages.indices.filter { matches(pages[$0], query) }
        if hits.isEmpty { return nil }
        if forward { return hits.first { $0 > from } ?? hits[0] }
        return hits.last { $0 < from } ?? hits[hits.count - 1]
    }
}

enum IBSpellText {
    /// Variables ({filename}, {headline:0,3} ...) blanked out (same length), so only typed words are checked.
    static func masked(_ s: String) -> String {
        var out = ""
        var depth = 0
        for u in s.utf16 {
            if u == 0x7B { depth += 1 }
            out.unicodeScalars.append(depth > 0 ? " " : (UnicodeScalar(u) ?? " "))
            if u == 0x7D && depth > 0 { depth -= 1 }
        }
        return out
    }
}
