// ElvisLook.swift
// 1.0.0-alpha.139 (user): an Elvis pane must look like Elvis at a glance, without cluttering it.
//   - the wordmark, faint, behind the row with the Back / Forward / Up, view and search buttons (just after
//     Back / Forward / Up; it runs behind the buttons when the pane is narrow), cut a little at top and bottom,
//     fading in and out from left to right;
//   - a 2-point Elvis-blue line along the top of the pane.
// The wordmark (Resources/Elvis) was made for PhotoLab by the user - not WoodWing's logo or font. It is kept as
// two grey masks (the letters, and the blue stroke of the V) and tinted for the theme, so it reads in light and
// dark. It never takes a click.

import AppKit
import ImageIO

final class ElvisWatermark: NSView {
    static let blue = NSColor(calibratedRed: 0.0, green: 0.41, blue: 0.87, alpha: 1)
    /// The strongest the wordmark gets (the middle of its fade).
    static let strength: CGFloat = 0.30

    private struct Mask { let w: Int; let h: Int; let bytes: [UInt8] }
    private static let letters = load("wordmark-letters")
    private static let accent = load("wordmark-accent")
    private static var tinted: [String: CGImage] = [:]

    /// Width / height of the wordmark.
    static var aspect: CGFloat {
        guard let m = letters, m.h > 0 else { return 7.27 }
        return CGFloat(m.w) / CGFloat(m.h)
    }

    private static func load(_ name: String) -> Mask? {
        guard let dir = Bundle.main.resourcePath else { return nil }
        let url = URL(fileURLWithPath: dir + "/Elvis/" + name + ".png")
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok: Bool = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? Mask(w: w, h: h, bytes: bytes) : nil
    }

    /// The mask as a picture of one colour whose opacity is the mask (cached per colour).
    private static func image(_ m: Mask, _ color: NSColor, key: String) -> CGImage? {
        let c = color.usingColorSpace(.deviceRGB) ?? color
        let k = key + String(format: "%.3f%.3f%.3f", c.redComponent, c.greenComponent, c.blueComponent)
        if let i = tinted[k] { return i }
        var px = [UInt8](repeating: 0, count: m.w * m.h * 4)
        let r = Double(c.redComponent), g = Double(c.greenComponent), b = Double(c.blueComponent)
        for i in 0..<(m.w * m.h) {
            let a = Double(m.bytes[i]) / 255
            px[i * 4] = UInt8(r * a * 255); px[i * 4 + 1] = UInt8(g * a * 255); px[i * 4 + 2] = UInt8(b * a * 255)
            px[i * 4 + 3] = m.bytes[i]
        }
        let made: CGImage? = px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: m.w, height: m.h, bitsPerComponent: 8, bytesPerRow: m.w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        if let i = made { tinted[k] = i }
        return made
    }

    /// The colour behind the wordmark (the bar's); the letters are black on a light bar and white on a dark one.
    var behind: NSColor = .black { didSet { needsDisplay = true } }

    static func isLight(_ c: NSColor) -> Bool {
        guard let s = c.usingColorSpace(.sRGB) else { return false }
        func lin(_ v: CGFloat) -> CGFloat { return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let y = 0.2126 * lin(s.redComponent) + 0.7152 * lin(s.greenComponent) + 0.0722 * lin(s.blueComponent)
        return y > 0.18          // about mid-grey to the eye
    }

    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    override func draw(_ dirtyRect: NSRect) {
        let light = ElvisWatermark.isLight(behind)
        guard let l = ElvisWatermark.letters, let a = ElvisWatermark.accent, let ctx = NSGraphicsContext.current?.cgContext,
              let li = ElvisWatermark.image(l, light ? .black : .white, key: "l"),
              let ai = ElvisWatermark.image(a, ElvisWatermark.blue, key: "a") else { return }
        // as tall as the bar's row and a little more: the letters are cut at top and bottom
        let h = bounds.height * 1.16
        let r = CGRect(x: bounds.minX, y: bounds.midY - h / 2, width: h * ElvisWatermark.aspect, height: h)
        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.interpolationQuality = .high
        ctx.draw(li, in: r)
        ctx.draw(ai, in: r)
        // fade in, hold, fade out (left to right)
        ctx.setBlendMode(.destinationIn)
        let s = ElvisWatermark.strength * (light ? 0.6 : 1)     // black ink reads stronger on a light bar
        let cols = [NSColor(white: 0, alpha: 0).cgColor, NSColor(white: 0, alpha: s).cgColor,
                    NSColor(white: 0, alpha: s).cgColor, NSColor(white: 0, alpha: 0).cgColor] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols, locations: [0, 0.28, 0.66, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: 0), end: CGPoint(x: min(r.maxX, bounds.maxX), y: 0), options: [])
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

/// The 2-point Elvis-blue line along the top of an Elvis pane.
final class ElvisLine: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }
    override func draw(_ dirtyRect: NSRect) {
        ElvisWatermark.blue.setFill()
        bounds.fill()
    }
}
