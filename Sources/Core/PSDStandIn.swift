// PSDStandIn.swift  (PhotoLab alpha.83: Photoshop files' details without their layers or picture)
// A Photoshop file (PSD/PSB) keeps every detail PhotoLab shows - EXIF, IPTC, XMP (stars, labels, colour
// class), ICC profile, resolution - in its image resources, near the start; the layers and the picture
// that follow can be hundreds of megabytes. Handed the whole file, macOS's ImageIO reads as much of it as
// it wants (on a share, for every PSD whose details are shown). So PhotoLab reads only the header, the
// colour mode data and the image resources, and gives ImageIO a stand-in: the same header with a 1 x 1
// picture, the same colour data and resources, no layers, and one raw pixel. Everything ImageIO reports
// comes from those bytes; the real width and height are taken from the header.
// Pure Foundation (tested in --phototest, T-PHOTO-97). Read-only.

import Foundation

enum PSDStandIn {
    struct Header: Equatable {
        let version: Int        // 1 = PSD, 2 = PSB
        let channels: Int
        let height: Int
        let width: Int
        let depth: Int          // bits per channel: 1, 8, 16, 32
        let mode: Int           // colour mode (3 = RGB, 4 = CMYK ...)
    }

    /// Colour mode data larger than this is not a real file's (indexed: 768 bytes; duotone: a few KB).
    static let maxColorMode = 1 << 20
    /// Image resources larger than this (a huge embedded preview or history): the stand-in is not used.
    static let maxResources = 32 << 20

    static func be16(_ b: [UInt8], _ at: Int) -> Int {
        return at + 2 <= b.count ? Int(b[at]) << 8 | Int(b[at + 1]) : 0
    }

    static func be32(_ b: [UInt8], _ at: Int) -> Int {
        guard at + 4 <= b.count else { return 0 }
        return Int(b[at]) << 24 | Int(b[at + 1]) << 16 | Int(b[at + 2]) << 8 | Int(b[at + 3])
    }

    /// The data of image resource `id` ("8BIM" blocks: id, padded Pascal name, size, data padded to even).
    static func resource(_ id: Int, in res: Data) -> Data? {
        let b = [UInt8](res)
        var pos = 0
        while pos + 12 <= b.count {
            guard b[pos] == 0x38, b[pos + 1] == 0x42, b[pos + 2] == 0x49, b[pos + 3] == 0x4D else { return nil }   // "8BIM"
            let rid = be16(b, pos + 4)
            let nameField = (1 + Int(b[pos + 6]) + 1) & ~1
            let sizeAt = pos + 6 + nameField
            guard sizeAt + 4 <= b.count else { return nil }
            let size = be32(b, sizeAt)
            let start = sizeAt + 4
            guard size >= 0, start + size <= b.count else { return nil }
            if rid == id { return Data(b[start..<(start + size)]) }
            pos = start + ((size + 1) & ~1)
        }
        return nil
    }

    /// The 26-byte file header, or nil if this is not a Photoshop file.
    static func header(_ d: Data) -> Header? {
        let b = [UInt8](d.prefix(26))
        guard b.count == 26, b[0] == 0x38, b[1] == 0x42, b[2] == 0x50, b[3] == 0x53 else { return nil }   // "8BPS"
        let v = be16(b, 4)
        guard v == 1 || v == 2 else { return nil }
        let h = Header(version: v, channels: be16(b, 12), height: be32(b, 14), width: be32(b, 18), depth: be16(b, 22), mode: be16(b, 24))
        guard h.channels >= 1, h.channels <= 56, h.width > 0, h.height > 0, [1, 8, 16, 32].contains(h.depth) else { return nil }
        return h
    }

    /// The stand-in file: `headerBytes` (the real 26) with a 1 x 1 picture, `colorMode` and `resources`
    /// as they are (without their length fields), an empty layer section and one raw pixel.
    static func make(_ h: Header, headerBytes: Data, colorMode: Data, resources: Data) -> Data {
        var hb = [UInt8](headerBytes.prefix(26))
        func put32(_ at: Int, _ v: Int) {
            hb[at] = UInt8((v >> 24) & 0xFF); hb[at + 1] = UInt8((v >> 16) & 0xFF)
            hb[at + 2] = UInt8((v >> 8) & 0xFF); hb[at + 3] = UInt8(v & 0xFF)
        }
        put32(14, 1)
        put32(18, 1)
        func len(_ n: Int) -> [UInt8] { return [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }
        var out = Data(hb)
        out.append(contentsOf: len(colorMode.count))
        out.append(colorMode)
        out.append(contentsOf: len(resources.count))
        out.append(resources)
        out.append(contentsOf: [UInt8](repeating: 0, count: h.version == 2 ? 8 : 4))   // no layers
        out.append(contentsOf: [0, 0] as [UInt8])                                      // raw picture data
        let bytesPerSample = h.depth == 1 ? 1 : h.depth / 8
        out.append(contentsOf: [UInt8](repeating: 0, count: h.channels * bytesPerSample))
        return out
    }
}
