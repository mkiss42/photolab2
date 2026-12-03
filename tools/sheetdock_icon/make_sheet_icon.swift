// make_sheet_icon.swift - build tool (not part of the app): draws the "PhotoLab Contact Sheet" Dock icon
// (alpha.95) - a sheet of paper with a grid of small pictures - as an .iconset folder for iconutil.
// usage: make_sheet_icon <out.iconset>
import AppKit

let a = CommandLine.arguments
guard a.count >= 2 else { print("usage: make_sheet_icon out.iconset"); exit(64) }
let outDir = a[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true, attributes: nil)

// Colours of the little pictures (sky, sea, grass, sunset ...), each a gradient top to bottom.
let pictures: [(NSColor, NSColor)] = [
    (NSColor(calibratedRed: 0.45, green: 0.70, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.20, green: 0.45, blue: 0.30, alpha: 1)),
    (NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.45, alpha: 1), NSColor(calibratedRed: 0.75, green: 0.30, blue: 0.25, alpha: 1)),
    (NSColor(calibratedRed: 0.60, green: 0.80, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.15, green: 0.35, blue: 0.65, alpha: 1)),
    (NSColor(calibratedRed: 0.85, green: 0.85, blue: 0.80, alpha: 1), NSColor(calibratedRed: 0.40, green: 0.38, blue: 0.35, alpha: 1)),
    (NSColor(calibratedRed: 0.95, green: 0.60, blue: 0.55, alpha: 1), NSColor(calibratedRed: 0.45, green: 0.20, blue: 0.40, alpha: 1)),
    (NSColor(calibratedRed: 0.70, green: 0.90, blue: 0.70, alpha: 1), NSColor(calibratedRed: 0.20, green: 0.50, blue: 0.20, alpha: 1)),
    (NSColor(calibratedRed: 0.40, green: 0.40, blue: 0.55, alpha: 1), NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.20, alpha: 1)),
    (NSColor(calibratedRed: 0.95, green: 0.90, blue: 0.60, alpha: 1), NSColor(calibratedRed: 0.70, green: 0.55, blue: 0.20, alpha: 1)),
    (NSColor(calibratedRed: 0.55, green: 0.75, blue: 0.85, alpha: 1), NSColor(calibratedRed: 0.30, green: 0.30, blue: 0.30, alpha: 1)),
]
// Photo Mechanic's colour classes on a few tiles (red, yellow, green).
let marks: [Int: NSColor] = [1: .systemRed, 4: .systemYellow, 8: .systemGreen]

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let u = s / 1024
    // The sheet: a light page, slightly rounded, with a soft shadow (macOS icon grid: ~ 824 px of 1024).
    let page = NSRect(x: 130 * u, y: 70 * u, width: 764 * u, height: 884 * u)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24 * u
    shadow.shadowOffset = NSSize(width: 0, height: -10 * u)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor(calibratedWhite: 0.97, alpha: 1).setFill()
    NSBezierPath(roundedRect: page, xRadius: 28 * u, yRadius: 28 * u).fill()
    NSGraphicsContext.restoreGraphicsState()
    // A dark header band, as a contact sheet's title.
    let band = NSRect(x: page.minX, y: page.maxY - 110 * u, width: page.width, height: 110 * u)
    let bandPath = NSBezierPath(roundedRect: band, xRadius: 28 * u, yRadius: 28 * u)
    NSColor(calibratedRed: 0.17, green: 0.19, blue: 0.23, alpha: 1).setFill()
    bandPath.fill()
    NSRect(x: band.minX, y: band.minY, width: band.width, height: 30 * u).fill()
    NSColor(calibratedWhite: 1, alpha: 0.85).setFill()
    NSBezierPath(roundedRect: NSRect(x: band.minX + 50 * u, y: band.midY - 14 * u, width: 300 * u, height: 28 * u), xRadius: 14 * u, yRadius: 14 * u).fill()
    // 3 x 3 pictures with a caption line under each.
    let cols = 3, rows = 3
    let gap = 36 * u
    let area = NSRect(x: page.minX + 54 * u, y: page.minY + 50 * u, width: page.width - 108 * u, height: band.minY - page.minY - 90 * u)
    let cw = (area.width - CGFloat(cols - 1) * gap) / CGFloat(cols)
    let ch = (area.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
    for r in 0..<rows {
        for c in 0..<cols {
            let i = r * cols + c
            let cell = NSRect(x: area.minX + CGFloat(c) * (cw + gap), y: area.maxY - CGFloat(r + 1) * ch - CGFloat(r) * gap, width: cw, height: ch)
            let pic = NSRect(x: cell.minX, y: cell.minY + ch * 0.22, width: cw, height: ch * 0.78)
            let g = NSGradient(starting: pictures[i].0, ending: pictures[i].1)!
            g.draw(in: NSBezierPath(roundedRect: pic, xRadius: 8 * u, yRadius: 8 * u), angle: -90)
            if let m = marks[i] {
                m.setFill()
                NSBezierPath(rect: NSRect(x: pic.minX, y: cell.minY + ch * 0.13, width: cw, height: ch * 0.06)).fill()
            }
            NSColor(calibratedWhite: 0.55, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: cell.minX + cw * 0.15, y: cell.minY, width: cw * 0.7, height: ch * 0.08),
                         xRadius: 4 * u, yRadius: 4 * u).fill()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
                   ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
                   ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: outDir + "/" + name + ".png"))
}
