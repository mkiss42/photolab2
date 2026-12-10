// ElvisCollectionIcon.swift
// 1.0.0-alpha.146 (user): an Elvis collection's picture - the user's icon (three stacked slabs, #A8A8A8), drawn
// here from its SVG's three shapes (viewBox 200 x 200, y down; back, middle, front - each front slab over the
// ones behind). Used for the list's icon and the Contact Sheet's picture of a collection.

import CoreGraphics

enum ElvisCollectionIcon {
    /// The SVG's polygons, in its own 200 x 200 space (y down).
    static let slabs: [[(CGFloat, CGFloat)]] = [
        [(105, 2), (105, 24), (161, 53), (161, 146), (185, 158), (185, 43)],
        [(55, 22), (55, 44), (111, 73), (111, 166), (135, 178), (135, 63)],
        [(5, 42), (5, 157), (85, 198), (85, 83)],
    ]

    /// The icon, `side` pixels square, on a clear background.
    static func image(side: Int) -> CGImage? {
        guard side > 0, let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let k = CGFloat(side) / 200
        ctx.setFillColor(red: 0xA8 / 255.0, green: 0xA8 / 255.0, blue: 0xA8 / 255.0, alpha: 1)
        ctx.setShouldAntialias(true)
        for poly in slabs {
            guard let first = poly.first else { continue }
            // SVG y runs down, CoreGraphics y up
            ctx.move(to: CGPoint(x: first.0 * k, y: CGFloat(side) - first.1 * k))
            for p in poly.dropFirst() { ctx.addLine(to: CGPoint(x: p.0 * k, y: CGFloat(side) - p.1 * k)) }
            ctx.closePath()
            ctx.fillPath()
        }
        return ctx.makeImage()
    }
}
