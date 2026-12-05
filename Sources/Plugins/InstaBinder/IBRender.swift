// IBRender.swift - InstaBinder: draws a page as it will print (pictures in their frames, turned verticals,
// captions in the binder's fonts) from the one geometry (IBLayouts). Used by the grid, Outs and the preview.

import AppKit

enum IBRender {
    /// The caption of a page, as drawn: the global caption (centred, the binder's font) and the custom caption
    /// on its own line (its alignment and style) or appended to the global caption's last line.
    static func caption(global: String, page: IBPage, settings s: IBSettings) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let gp = NSMutableParagraphStyle()
        gp.alignment = .center
        let gf = IBFonts.font(s.fontFamily, s.fontStyle, s.fontSize)
        let ga: [NSAttributedString.Key: Any] = [.font: gf, .paragraphStyle: gp, .foregroundColor: NSColor.black]
        out.append(NSAttributedString(string: global, attributes: ga))
        let custom = page.custom
        if !custom.isEmpty {
            let cf = IBFonts.font(s.fontFamily, page.customStyle, s.fontSize)
            if page.customNewLine {
                let cp = NSMutableParagraphStyle()
                cp.alignment = page.customAlign == .left ? .left : (page.customAlign == .right ? .right : .center)
                if !global.isEmpty { out.append(NSAttributedString(string: "\n", attributes: ga)) }
                out.append(NSAttributedString(string: custom, attributes: [.font: cf, .paragraphStyle: cp, .foregroundColor: NSColor.black]))
            } else {
                out.append(NSAttributedString(string: (global.isEmpty ? "" : " ") + custom,
                                              attributes: [.font: cf, .paragraphStyle: gp, .foregroundColor: NSColor.black]))
            }
        }
        return out
    }

    /// Draws a picture into `rect` (as displayed) turned `quarters` quarter turns clockwise (flipped context).
    static func drawImage(_ img: NSImage, in rect: CGRect, quarters: Int, alpha: CGFloat = 1) {
        let q = (quarters % 4 + 4) % 4
        let hints: [NSImageRep.HintKey: Any] = [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)]
        if q == 0 {
            img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: hints)
            return
        }
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: rect.midX, yBy: rect.midY)
        t.rotate(byDegrees: CGFloat(90 * q))           // flipped context: clockwise on the page
        t.concat()
        let r = q % 2 == 1 ? NSRect(x: -rect.height / 2, y: -rect.width / 2, width: rect.height, height: rect.width)
                           : NSRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: hints)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A custom layout's slot as its shape (oval, polygon) or its rectangle.
    static func slotPath(_ ref: IBCustomRef?, _ k: Int?, _ r: CGRect) -> NSBezierPath {
        guard let ref = ref, let k = k else { return NSBezierPath(rect: r) }
        switch ref.shape(k) {
        case "oval": return NSBezierPath(ovalIn: r)
        case "polygon":
            let pts = ref.path(k)
            guard pts.count >= 3 else { return NSBezierPath(rect: r) }
            let b = NSBezierPath()
            b.move(to: pts[0])
            for p in pts.dropFirst() { b.line(to: p) }
            b.close()
            return b
        default: return NSBezierPath(rect: r)
        }
    }

    static func usable(_ img: NSImage?) -> NSImage? {
        guard let i = img, i.isValid, !i.representations.isEmpty else { return nil }
        return i
    }

    /// Draws `page` in page points (0,0 at the top left; the current context must be flipped).
    static func draw(_ page: IBPage, settings s: IBSettings, caption: NSAttributedString, turns: [String: Int], large: Bool = false,
                     customCaption: NSAttributedString? = nil, onScreen: Bool = true) {
        let spec = s.spec
        let pics = IBPictures.shared
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: spec.pageWidth, height: spec.pageHeight).fill()
        if let ref = page.customRef {
            // the layout's own page (decorations), as InDesign drew it when it was imported
            if let pv = usable(IBLayoutLibrary.shared.preview(ref.id)) {
                pv.draw(in: NSRect(x: 0, y: 0, width: ref.width, height: ref.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if onScreen {
                for (k, r) in ref.slots.enumerated() where k < page.cslots.count && page.cslots[k].isEmpty {
                    NSColor(white: 0.93, alpha: 1).setFill()
                    slotPath(ref, k, r).fill()
                    let b = slotPath(ref, k, r.insetBy(dx: 1, dy: 1))
                    b.lineWidth = 2
                    b.setLineDash([8, 6], count: 2, phase: 0)
                    NSColor(white: 0.6, alpha: 1).setStroke()
                    b.stroke()
                }
            }
            if let cc = customCaption, cc.length > 0, let r = ref.customCaption {
                cc.draw(with: r.insetBy(dx: 2, dy: 2), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
        let geo = IBGeometry.page(page, settings: s, aspect: { pics.aspect($0) }, turns: { turns[$0] ?? 0 })
        for (i, slot) in geo.slots.enumerated() where i < page.images.count {
            let path = page.images[i]
            NSGraphicsContext.saveGraphicsState()
            slotPath(page.customRef, page.isCustom ? page.slot(of: path) : nil, slot.frame).addClip()
            NSColor(white: 0.88, alpha: 1).setFill()
            slot.frame.fill()
            if let img = usable(pics.image(path, large: large)) {
                drawImage(img, in: slot.image, quarters: slot.quarters)
            } else if pics.isMissing(path) {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: NSColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1)]
                let t = ("Missing: " + IBNames.base(path)) as NSString
                let sz = t.size(withAttributes: a)
                t.draw(at: NSPoint(x: slot.frame.midX - sz.width / 2, y: slot.frame.midY - sz.height / 2), withAttributes: a)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard caption.length > 0, geo.caption.width > 0 else { return }
        let box = geo.caption
        if geo.captionRotated {
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: box.midX, yBy: box.midY)
            t.rotate(byDegrees: 90)
            t.concat()
            let r = NSRect(x: -box.height / 2, y: -box.width / 2, width: box.height, height: box.width)
            caption.draw(with: r.insetBy(dx: 2, dy: 2), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSGraphicsContext.restoreGraphicsState()
        } else {
            caption.draw(with: box.insetBy(dx: 2, dy: 2), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// Which picture of `page` is at `p` (page points), or nil (margins, gaps, caption).
    static func picture(at p: CGPoint, of page: IBPage, settings s: IBSettings, turns: [String: Int]) -> Int? {
        let geo = IBGeometry.page(page, settings: s, aspect: { IBPictures.shared.aspect($0) }, turns: { turns[$0] ?? 0 })
        for (i, slot) in geo.slots.enumerated() where slot.frame.contains(p) { return i }
        return nil
    }
}
