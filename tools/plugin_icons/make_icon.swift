// make_icon.swift - build tool (not part of the app): draws a plugin's 256 px icon as PNG.
// usage: make_icon <out.png> <glyph text> <hex colour>
import AppKit

let a = CommandLine.arguments
guard a.count >= 4 else { print("usage: make_icon out.png TEXT RRGGBB"); exit(64) }
let out = a[1], glyph = a[2], hex = a[3]
var rgb: UInt64 = 0
Scanner(string: hex).scanHexInt64(&rgb)
let colour = NSColor(calibratedRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
let s: CGFloat = 256
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s), bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let r = NSRect(x: 16, y: 16, width: s - 32, height: s - 32)
let g = NSGradient(starting: colour.blended(withFraction: 0.25, of: .white)!, ending: colour.blended(withFraction: 0.2, of: .black)!)!
g.draw(in: NSBezierPath(roundedRect: r, xRadius: 52, yRadius: 52), angle: -90)
let p = NSMutableParagraphStyle(); p.alignment = .center
let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: glyph.count > 2 ? 74 : 96), .foregroundColor: NSColor.white, .paragraphStyle: p]
let t = glyph as NSString
let h = t.size(withAttributes: attrs).height
t.draw(in: NSRect(x: 16, y: (s - h) / 2, width: s - 32, height: h), withAttributes: attrs)
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
