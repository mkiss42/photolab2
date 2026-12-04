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

    /// Draws `page` in page points (0,0 at the top left; the current context must be flipped).
    static func draw(_ page: IBPage, settings s: IBSettings, caption: NSAttributedString, large: Bool = false) {
        let spec = s.spec
        let pics = IBPictures.shared
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: spec.pageWidth, height: spec.pageHeight).fill()
        let geo = IBGeometry.page(page.layout, aspects: page.images.map { pics.aspect($0) }, fill: page.fills(s), spec: spec)
        for (i, slot) in geo.slots.enumerated() where i < page.images.count {
            let path = page.images[i]
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: slot.frame).addClip()
            NSColor(white: 0.88, alpha: 1).setFill()
            slot.frame.fill()
            if let img = pics.image(path, large: large), img.isValid, !img.representations.isEmpty {
                if slot.rotated {
                    let t = NSAffineTransform()
                    t.translateX(by: slot.image.midX, yBy: slot.image.midY)
                    t.rotate(byDegrees: 90)            // flipped context: turns clockwise on the page
                    t.concat()
                    let r = NSRect(x: -slot.image.height / 2, y: -slot.image.width / 2, width: slot.image.height, height: slot.image.width)
                    img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
                } else {
                    img.draw(in: slot.image, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
                }
            } else if pics.isMissing(path) {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: NSColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1)]
                let t = ("Missing: " + IBNames.base(path)) as NSString
                let sz = t.size(withAttributes: a)
                t.draw(at: NSPoint(x: slot.frame.midX - sz.width / 2, y: slot.frame.midY - sz.height / 2), withAttributes: a)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard caption.length > 0 else { return }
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
    static func picture(at p: CGPoint, of page: IBPage, settings s: IBSettings) -> Int? {
        let geo = IBGeometry.page(page.layout, aspects: page.images.map { IBPictures.shared.aspect($0) }, fill: page.fills(s), spec: s.spec)
        for (i, slot) in geo.slots.enumerated() where slot.frame.contains(p) { return i }
        return nil
    }
}
