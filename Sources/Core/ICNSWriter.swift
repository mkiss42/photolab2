// ICNSWriter.swift - alpha.84 (user): custom icons (Settings > Appearance) are saved as .icns files with
// every size macOS uses, Retina ones included. Platform-independent (T-SAFE-94): the caller makes the
// PNGs, this puts them in the icns container.

import Foundation

enum ICNSWriter {
    /// Pixel size -> the icns element types that hold a PNG of that size (16@2x is 32 pixels, etc.).
    static let types: [(pixels: Int, type: String)] = [
        (16, "icp4"), (32, "icp5"), (32, "ic11"), (64, "icp6"), (64, "ic12"),
        (128, "ic07"), (256, "ic08"), (256, "ic13"), (512, "ic09"), (512, "ic14"), (1024, "ic10"),
    ]
    static var pixelSizes: [Int] { return Array(Set(types.map { $0.pixels })).sorted() }

    /// The icns file for PNGs by pixel size (sizes missing from `pngs` are left out).
    static func make(_ pngs: [Int: Data]) -> Data {
        var body = Data()
        for t in types {
            guard let png = pngs[t.pixels] else { continue }
            body.append(contentsOf: Array(t.type.utf8))
            body.append(contentsOf: be32(UInt32(png.count + 8)))
            body.append(png)
        }
        var out = Data(Array("icns".utf8))
        out.append(contentsOf: be32(UInt32(body.count + 8)))
        out.append(body)
        return out
    }

    /// The element types in an icns file, in order (nil if it isn't one) - for checks.
    static func elements(_ d: Data) -> [(type: String, length: Int)]? {
        let b = [UInt8](d)
        guard b.count >= 8, String(bytes: b[0..<4], encoding: .ascii) == "icns", Int(rd32(b, 4)) == b.count else { return nil }
        var out: [(String, Int)] = []
        var i = 8
        while i + 8 <= b.count {
            let t = String(bytes: b[i..<(i + 4)], encoding: .ascii) ?? "????"
            let n = Int(rd32(b, i + 4))
            if n < 8 || i + n > b.count { return nil }
            out.append((t, n))
            i += n
        }
        return i == b.count ? out : nil
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        return [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }
    private static func rd32(_ b: [UInt8], _ i: Int) -> UInt32 {
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
}
