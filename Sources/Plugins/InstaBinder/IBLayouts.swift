// IBLayouts.swift - InstaBinder: page layouts, drop zones and page geometry (docs/INSTABINDER.md sections
// 2-3). Pure logic: the grid, the preview, the crop tool and (later) the InDesign export all use this one
// geometry, so what the grid shows is what is exported. Foundation + CoreGraphics only (self-tested in CI).

import Foundation
import CoreGraphics

/// How a page's pictures are arranged. Raw values are saved in the working file.
enum IBLayout: String {
    case one = "1"
    case h2 = "2h"      // side by side
    case v2 = "2v"      // stacked
    case h3 = "3h"      // three columns
    case v3 = "3v"      // three rows
    case l3 = "3L"      // big left, two stacked right   [big, right top, right bottom]
    case r3 = "3R"      // two stacked left, big right   [left top, left bottom, big]
    case t3 = "3T"      // big top, two side by side below [big, bottom left, bottom right]
    case b3 = "3B"      // two side by side on top, big bottom [top left, top right, big]
    case q4 = "4"       // 2 x 2                          [TL, TR, BL, BR]

    var count: Int {
        switch self {
        case .one: return 1
        case .h2, .v2: return 2
        case .h3, .v3, .l3, .r3, .t3, .b3: return 3
        case .q4: return 4
        }
    }

    /// Cells as (column, row, column span, row span) on a grid of `grid` columns x rows, in picture order.
    var grid: (cols: Int, rows: Int, cells: [(Int, Int, Int, Int)]) {
        switch self {
        case .one: return (1, 1, [(0, 0, 1, 1)])
        case .h2: return (2, 1, [(0, 0, 1, 1), (1, 0, 1, 1)])
        case .v2: return (1, 2, [(0, 0, 1, 1), (0, 1, 1, 1)])
        case .h3: return (3, 1, [(0, 0, 1, 1), (1, 0, 1, 1), (2, 0, 1, 1)])
        case .v3: return (1, 3, [(0, 0, 1, 1), (0, 1, 1, 1), (0, 2, 1, 1)])
        case .l3: return (2, 2, [(0, 0, 1, 2), (1, 0, 1, 1), (1, 1, 1, 1)])
        case .r3: return (2, 2, [(0, 0, 1, 1), (0, 1, 1, 1), (1, 0, 1, 2)])
        case .t3: return (2, 2, [(0, 0, 2, 1), (0, 1, 1, 1), (1, 1, 1, 1)])
        case .b3: return (2, 2, [(0, 0, 1, 1), (1, 0, 1, 1), (0, 1, 2, 1)])
        case .q4: return (2, 2, [(0, 0, 1, 1), (1, 0, 1, 1), (0, 1, 1, 1), (1, 1, 1, 1)])
        }
    }

    /// The cells inside `box`, `gap` between neighbours (equal cells on each grid line).
    func cells(in box: CGRect, gap: CGFloat) -> [CGRect] {
        let g = grid
        let cw = (box.width - CGFloat(g.cols - 1) * gap) / CGFloat(g.cols)
        let ch = (box.height - CGFloat(g.rows - 1) * gap) / CGFloat(g.rows)
        return g.cells.map { c in
            let x = box.minX + CGFloat(c.0) * (cw + gap), y = box.minY + CGFloat(c.1) * (ch + gap)
            return CGRect(x: x, y: y, width: CGFloat(c.2) * cw + CGFloat(c.2 - 1) * gap, height: CGFloat(c.3) * ch + CGFloat(c.3 - 1) * gap)
        }
    }

    static func defaultFor(count: Int) -> IBLayout {
        switch count {
        case 2: return .h2
        case 3: return .h3
        case 4: return .q4
        default: return .one
        }
    }
}

/// Where a single picture dropped on a page goes.
enum IBZone: Equatable {
    case left, right, top, bottom          // a page with one picture
    case column(Int), row(Int)             // insert as column / row 0-2 (two pictures)
    case corner(top: Bool, left: Bool)     // splits that half (two pictures)
    case quadrant(Int)                     // 0 TL, 1 TR, 2 BL, 3 BR (three: 4-up; four: replaces)
    case slot(Int)                         // a custom layout's slot (taken: replaces)
    case replace(Int)                      // alpha.117: takes the place of a placeholder or highlighted picture
}

enum IBDrop {
    /// The zone under `p` (unit coordinates of the page, y down) for a page with `layout`. `alt` (Option held):
    /// the other set of zones on a page with two pictures.
    static func zone(_ layout: IBLayout, at p: CGPoint, alt: Bool) -> IBZone {
        let x = min(max(p.x, 0), 1), y = min(max(p.y, 0), 1)
        switch layout.count {
        case 1:
            let dx = x - 0.5, dy = y - 0.5
            if abs(dx) >= abs(dy) { return dx < 0 ? .left : .right }
            return dy < 0 ? .top : .bottom
        case 2:
            func band(_ v: CGFloat) -> Int { return v < 1.0 / 3 ? 0 : (v > 2.0 / 3 ? 2 : 1) }
            let sideBySide = layout != .v2
            if alt { return sideBySide ? .row(band(y)) : .column(band(x)) }
            if sideBySide {
                let col = band(x)
                if col == 1 { return .column(1) }
                if y < 0.3 { return .corner(top: true, left: col == 0) }
                if y > 0.7 { return .corner(top: false, left: col == 0) }
                return .column(col)
            }
            let row = band(y)
            if row == 1 { return .row(1) }
            if x < 0.3 { return .corner(top: row == 0, left: true) }
            if x > 0.7 { return .corner(top: row == 0, left: false) }
            return .row(row)
        default:
            return .quadrant((y < 0.5 ? 0 : 2) + (x < 0.5 ? 0 : 1))
        }
    }

    /// The page after a picture `n` is dropped on `zone`: its layout, its pictures in cell order, the index
    /// of the new picture, and the picture a 4-up gave up (it becomes its own page right after).
    static func apply<T>(_ layout: IBLayout, _ items: [T], _ zone: IBZone, _ n: T) -> (layout: IBLayout, items: [T], newIndex: Int, spill: T?) {
        func ins(_ arr: [T], _ i: Int) -> [T] { var a = arr; a.insert(n, at: min(max(i, 0), a.count)); return a }
        switch (items.count, zone) {
        case (1, .left): return (.h2, [n, items[0]], 0, nil)
        case (1, .right): return (.h2, [items[0], n], 1, nil)
        case (1, .top): return (.v2, [n, items[0]], 0, nil)
        case (1, .bottom): return (.v2, [items[0], n], 1, nil)
        case (2, .column(let c)): return (.h3, ins(items, c), min(c, 2), nil)
        case (2, .row(let r)): return (.v3, ins(items, r), min(r, 2), nil)
        case (2, .corner(top: let top, left: let left)):
            let a = items[0], b = items[1]
            if layout == .v2 {
                // stacked: the top or bottom half splits left / right
                if top { return left ? (.b3, [n, a, b], 0, nil) : (.b3, [a, n, b], 1, nil) }
                return left ? (.t3, [a, n, b], 1, nil) : (.t3, [a, b, n], 2, nil)
            }
            // side by side: the left or right half splits top / bottom
            if left { return top ? (.r3, [n, a, b], 0, nil) : (.r3, [a, n, b], 1, nil) }
            return top ? (.l3, [a, n, b], 1, nil) : (.l3, [a, b, n], 2, nil)
        case (3, .quadrant(let q)): return (.q4, ins(items, q), min(q, 3), nil)
        case (4, .quadrant(let q)):
            var a = items
            let old = a[q]
            a[q] = n
            return (.q4, a, q, old)
        default:
            // A zone that does not fit the page (should not happen): add as the last picture if there is room.
            if items.count < 4 { let a = items + [n]; return (IBLayout.defaultFor(count: a.count), a, a.count - 1, nil) }
            return (layout, items, -1, n)
        }
    }

    /// The page after its picture at `index` is taken out: it lays itself out for the pictures left.
    static func removing<T>(_ layout: IBLayout, _ items: [T], at index: Int) -> (layout: IBLayout, items: [T]) {
        guard index >= 0 && index < items.count else { return (layout, items) }
        var a = items
        a.remove(at: index)
        switch (layout, index) {
        case (_, _) where a.count <= 1: return (.one, a)
        case (.h3, _): return (.h2, a)
        case (.v3, _): return (.v2, a)
        case (.l3, 0), (.r3, 2): return (.v2, a)         // the big one went: the stacked two remain
        case (.l3, _), (.r3, _): return (.h2, a)
        case (.t3, 0), (.b3, 2): return (.h2, a)
        case (.t3, _), (.b3, _): return (.v2, a)
        case (.q4, 0), (.q4, 1): return (.t3, a)         // the top row lost one: what is left above becomes big
        case (.q4, _): return (.b3, a)
        default: return (IBLayout.defaultFor(count: a.count), a)
        }
    }
}

// MARK: - Page geometry

/// The settings that shape a page (points; US Letter landscape, as BinderDrop's page).
struct IBPageSpec {
    var pageWidth: CGFloat = 792
    var pageHeight: CGFloat = 612
    var margin: CGFloat = 9
    var captionDepth: CGFloat = 36
    var gap: CGFloat = 9
    var holePunch = true
    var holePunchDepth: CGFloat = 36
    var rotateVerticals = true
}

struct IBSlotGeo {
    var frame: CGRect           // the picture's frame on the page (what shows)
    var image: CGRect           // where the whole picture is drawn, as displayed (may reach past the frame: cropped)
    var rotated: Bool           // the page turns this (vertical) picture 90 degrees clockwise
    var quarters = 0            // quarter turns clockwise the picture is drawn with (its own turns + the page's)
}

struct IBPageGeo {
    var slots: [IBSlotGeo]
    var caption: CGRect         // as displayed (a rotated caption: the strip along the left edge)
    var captionRotated: Bool
    /// alpha.128: a caption under each picture (a page with "each photo has a custom caption"), by slot.
    var shotCaps: [CGRect] = []
}

enum IBGeometry {
    /// `size` scaled to fit inside (fill: to cover) `box`, centred.
    static func place(_ aspect: CGFloat, in box: CGRect, fill: Bool) -> CGRect {
        let a = aspect > 0 ? aspect : 1.5
        var w = box.width, h = w / a
        if (h > box.height) != fill { h = box.height; w = h * a }
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    /// The page: `aspects` = width / height of each picture as it stands (nil: not known yet, 3:2 assumed).
    /// `fill`: the pictures fill their frames (cropped) instead of fitting.
    static func page(_ layout: IBLayout, aspects: [CGFloat?], fill: Bool, spec s: IBPageSpec, shotCaptions: Bool = false) -> IBPageGeo {
        let pw = s.pageWidth, ph = s.pageHeight, m = s.margin, cd = s.captionDepth
        let top = s.holePunch ? max(m, s.holePunchDepth) : m
        let bottom = ph - m
        // The picture area of a horizontal page, as BinderDrop's: full width, centred on the page's middle,
        // a caption's depth kept above and below.
        let maxHalf = max(10, min(ph / 2 - max(top, m + cd), bottom - cd - ph / 2))
        let maxH = 2 * maxHalf
        let fullW = pw - 2 * m

        if layout == .one {
            let a = aspects.first.flatMap { $0 } ?? 1.5
            let portrait = a < 1 / 1.0005
            if portrait && s.rotateVerticals {
                // Turned clockwise, caption along the left edge (as BinderDrop's verticals).
                let area = CGRect(x: cd, y: top, width: pw - m - cd, height: bottom - top)
                let shown = 1 / a                                   // displayed aspect after turning
                let frame = fill ? area : place(shown, in: area, fill: false)
                let image = place(shown, in: frame, fill: true)
                let cap = CGRect(x: 0, y: area.minY, width: cd, height: area.height)
                return IBPageGeo(slots: [IBSlotGeo(frame: frame, image: image, rotated: true)], caption: cap, captionRotated: true)
            }
            let area = CGRect(x: m, y: ph / 2 - maxHalf, width: fullW, height: maxH)
            var frame = fill ? area : place(a, in: area, fill: false)
            if !fill { frame.origin.y = ph / 2 - frame.height / 2 }
            let image = place(a, in: frame, fill: true)
            let cap = CGRect(x: m, y: frame.maxY, width: fullW, height: cd)
            return IBPageGeo(slots: [IBSlotGeo(frame: frame, image: image, rotated: false)], caption: cap, captionRotated: false)
        }

        // Several pictures: the area of a full-width 3:2 horizontal single, cells inside it.
        var bw = fullW, bh = bw / 1.5
        if bh > maxH { bh = maxH; bw = bh * 1.5 }
        let block = CGRect(x: pw / 2 - bw / 2, y: ph / 2 - bh / 2, width: bw, height: bh)
        let cells0 = layout.cells(in: block, gap: s.gap)
        // alpha.128: a caption under each picture - each cell gives its bottom strip to it (pictures stacked
        // on top of each other get the caption's depth between them)
        let shotDepth = min(s.captionDepth, block.height / 4)
        let cells = shotCaptions ? cells0.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: max(10, $0.height - shotDepth)) } : cells0
        var slots: [IBSlotGeo] = []
        for (i, c) in cells.enumerated() {
            let a = (i < aspects.count ? aspects[i] : nil) ?? 1.5
            if fill {
                slots.append(IBSlotGeo(frame: c, image: place(a, in: c, fill: true), rotated: false))
            } else {
                let f = place(a, in: c, fill: false)
                slots.append(IBSlotGeo(frame: f, image: f, rotated: false))
            }
        }
        let cap = CGRect(x: m, y: block.maxY, width: fullW, height: cd)
        var geo = IBPageGeo(slots: slots, caption: cap, captionRotated: false)
        if shotCaptions { geo.shotCaps = cells0.map { CGRect(x: $0.minX, y: $0.maxY - shotDepth, width: $0.width, height: shotDepth) } }
        return geo
    }
}

extension IBGeometry {
    /// `frame` showing `region` (fractions of the picture) of a picture: where the whole picture lies.
    static func imageRect(frame f: CGRect, region r: CGRect) -> CGRect {
        let w = f.width / max(r.width, 0.0001), h = f.height / max(r.height, 0.0001)
        return CGRect(x: f.minX - r.minX * w, y: f.minY - r.minY * h, width: w, height: h)
    }

    /// A region of a picture as seen after the picture is turned a quarter clockwise.
    static func turnedRegion(_ r: CGRect) -> CGRect {
        return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
    }

    /// The page with its pictures' own turns and crops (the crop tool): what the grid, the preview and the
    /// export all use. `aspect`: width / height of a picture as it stands; `turns`: its quarter turns.
    static func page(_ page: IBPage, settings s: IBSettings, aspect: (String) -> CGFloat?, turns: (String) -> Int) -> IBPageGeo {
        let t = page.images.map { (turns($0) % 4 + 4) % 4 }
        var shown: [CGFloat] = []
        for i in 0..<page.images.count {
            let a = IBPlaceholder.from(page.images[i])?.aspect ?? aspect(page.images[i]) ?? 1.5
            shown.append(t[i] % 2 == 1 ? 1 / a : a)
        }
        if let ref = page.customRef {
            // A custom layout: each picture fills its slot; the crop tool only moves and scales it there.
            var slots: [IBSlotGeo] = []
            for (i, path) in page.images.enumerated() {
                let f = page.slot(of: path).flatMap { $0 < ref.slots.count ? ref.slots[$0] : nil } ?? .zero
                var im = IBGeometry.place(shown[i], in: f, fill: true)
                if case .multi(_, let ci)? = page.crops[path] { im = ci }
                slots.append(IBSlotGeo(frame: f, image: im, rotated: false, quarters: t[i]))
            }
            return IBPageGeo(slots: slots, caption: ref.caption ?? .zero, captionRotated: false)
        }
        if page.layout == .one, let path = page.images.first {
            if case .single(let box, let scale)? = page.crops[path] {
                let reg = IBCrop.region(box: box, scale: scale)
                let visible = shown[0] * reg.width / max(reg.height, 0.0001)
                var geo = IBGeometry.page(.one, aspects: [visible], fill: false, spec: s.spec)
                var slot = geo.slots[0]
                let r = slot.rotated ? turnedRegion(reg) : reg
                slot.image = imageRect(frame: slot.frame, region: r)
                slot.quarters = t[0] + (slot.rotated ? 1 : 0)
                geo.slots[0] = slot
                return geo
            }
            var geo = IBGeometry.page(.one, aspects: [shown[0]], fill: page.fills(s), spec: s.spec)
            geo.slots[0].quarters = t[0] + (geo.slots[0].rotated ? 1 : 0)
            return geo
        }
        var geo = IBGeometry.page(page.layout, aspects: shown.map { Optional($0) }, fill: page.fills(s), spec: s.spec, shotCaptions: page.hasShotCaptions)
        for i in 0..<min(geo.slots.count, page.images.count) {
            geo.slots[i].quarters = t[i]
            if case .multi(let f, let im)? = page.crops[page.images[i]] {
                geo.slots[i].frame = f
                geo.slots[i].image = im
            }
        }
        return geo
    }

    /// The frames a multi-picture page has without crops (the crop tool snaps to them; Reset goes back).
    static func defaultCells(_ page: IBPage, settings s: IBSettings) -> [CGRect] {
        var plain = page
        plain.crops = [:]
        plain.fit = "fill"
        return IBGeometry.page(plain, settings: s, aspect: { _ in 1.5 }, turns: { _ in 0 }).slots.map { $0.frame }
    }
}

/// alpha.128 (user): the crop tool's free-hand moves as InDesign's - Shift keeps proportions (or a move's
/// direction to 0 / 45 / 90 degrees), Option works from the centre. Plain geometry (self-tested: T-IB-29).
enum IBDrag {
    /// A move held to the nearest of the eight directions.
    static func constrain(_ dx: CGFloat, _ dy: CGFloat) -> (CGFloat, CGFloat) {
        let ax = abs(dx), ay = abs(dy)
        if ax > ay * 2.4142 { return (dx, 0) }
        if ay > ax * 2.4142 { return (0, dy) }
        let m = (ax + ay) / 2
        return (dx < 0 ? -m : m, dy < 0 ? -m : m)
    }

    /// `r0` with the edges l / r / t / b moved by dx / dy. `keep`: the proportions stay (a corner: the larger
    /// change wins; a side: the other side follows, centred). `center`: the opposite edges move the other way.
    static func resize(_ r0: CGRect, l: Bool, r: Bool, t: Bool, b: Bool, dx: CGFloat, dy: CGFloat, keep: Bool, center: Bool,
                       minW: CGFloat, minH: CGFloat) -> CGRect {
        var x0 = r0.minX, x1 = r0.maxX, y0 = r0.minY, y1 = r0.maxY
        if l { x0 += dx; if center { x1 -= dx } }
        if r { x1 += dx; if center { x0 -= dx } }
        if t { y0 += dy; if center { y1 -= dy } }
        if b { y1 += dy; if center { y0 -= dy } }
        var w = max(minW, x1 - x0), h = max(minH, y1 - y0)
        if keep && r0.width > 0 && r0.height > 0 {
            let a = r0.width / r0.height
            let horiz = l || r, vert = t || b
            if horiz && !vert { h = w / a } else if vert && !horiz { w = h * a } else if abs(w / r0.width - 1) >= abs(h / r0.height - 1) { h = w / a } else { w = h * a }
            if w < minW { w = minW; h = w / a }
            if h < minH { h = minH; w = h * a }
        }
        let nx: CGFloat, ny: CGFloat
        if center { nx = r0.midX - w / 2 } else if l && !r { nx = r0.maxX - w } else if r && !l { nx = r0.minX } else { nx = r0.midX - w / 2 }
        if center { ny = r0.midY - h / 2 } else if t && !b { ny = r0.maxY - h } else if b && !t { ny = r0.minY } else { ny = r0.midY - h / 2 }
        return CGRect(x: nx, y: ny, width: w, height: h)
    }

    /// How much a picture grows when its handle (hx, hy: 0, 0.5 or 1 across / down it) is dragged from `h0`
    /// to `p`, the anchor (the opposite corner or side, or the centre) staying put.
    static func scaleFactor(anchor a: CGPoint, handle h0: CGPoint, to p: CGPoint, hx: CGFloat, hy: CGFloat) -> CGFloat {
        let vx = h0.x - a.x, vy = h0.y - a.y
        if hy == 0.5 || abs(vy) < 0.001 { return abs(vx) < 0.001 ? 1 : (p.x - a.x) / vx }
        if hx == 0.5 || abs(vx) < 0.001 { return (p.y - a.y) / vy }
        return ((p.x - a.x) * vx + (p.y - a.y) * vy) / (vx * vx + vy * vy)
    }
}
