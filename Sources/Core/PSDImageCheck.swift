// PSDImageCheck.swift
// alpha.60 (user: "applying metadata to PSDs doesn't seem to work"): proves a rewritten PSD holds exactly
// the same picture as the original, natively. ExifTool can't fingerprint a PSD's picture data (its
// ImageDataHash has no PSD support), which is why PSDs were refused until now.
// A PSD is: a 26-byte header, the colour mode data, the image resources (where XMP, IPTC and the other
// metadata live, each resource a block of its own), then the layers and masks and the merged picture.
// A metadata change may only change the metadata resources; so the header, the colour mode data, every
// OTHER resource (ICC profile, resolution, paths, guides, ...) and everything after the resources must be
// byte-for-byte identical. PSB (large document format) is not handled here: PSBs are not written.
// Read-only. nil = not a PSD this check understands (and then nothing is written).

import Foundation

enum PSDImageCheck {
    /// Resources a metadata write may change: IPTC (1028), copyright flag (1034), URL (1035), EXIF data 1
    /// and 3 (1058, 1059), XMP (1060), the IPTC digest (1061).
    /// alpha.64 (user: every PSD failed with E-OP-VERIFY): ExifTool re-serializes a PSD's EXIF resource
    /// whenever it edits IPTC or XMP there (WritePhotoshop.pl, on purpose); EXIF written by Photoshop /
    /// Camera Raw then comes back laid out differently though no value changed. EXIF is metadata - no
    /// pixel lives there - so it may change; the picture, the colour profile and the layers may not.
    static let metadataResources: Set<Int> = [1028, 1034, 1035, 1058, 1059, 1060, 1061]

    struct Layout: Equatable {
        let colorMode: Range<Int>          // header + colour mode data (from 0)
        let tail: Range<Int>               // layers and masks + picture data, to the end of the file
        let resources: [Int: [Data]]       // every resource other than the metadata ones, by id, in order
    }

    static func isPSD(_ path: String) -> Bool { return Paths.fileExtension(path).lowercased() == "psd" }

    static func layout(_ d: Data) -> Layout? {
        let n = d.count
        return d.withUnsafeBytes { (p: UnsafePointer<UInt8>) -> Layout? in
            func u16(_ o: Int) -> Int { return Int(p[o]) << 8 | Int(p[o + 1]) }
            func u32(_ o: Int) -> Int { return u16(o) << 16 | u16(o + 2) }
            // "8BPS", version 1 (PSD; 2 would be PSB)
            guard n >= 34, p[0] == 0x38, p[1] == 0x42, p[2] == 0x50, p[3] == 0x53, u16(4) == 1 else { return nil }
            let cmLen = u32(26)
            let resStart = 30 + cmLen
            guard resStart + 4 <= n else { return nil }
            let resLen = u32(resStart)
            let resEnd = resStart + 4 + resLen
            guard resEnd <= n else { return nil }
            var res: [Int: [Data]] = [:]
            var i = resStart + 4
            while i < resEnd {
                guard i + 6 <= resEnd else { return nil }
                // signature "8BIM" (or "MeSa", "PHUT", "AgHg", "DCSR" from other apps)
                let id = u16(i + 4)
                var j = i + 6
                guard j < resEnd else { return nil }
                let nameLen = Int(p[j])
                j += 1 + nameLen
                if (1 + nameLen) % 2 == 1 { j += 1 }           // the Pascal name is padded to an even length
                guard j + 4 <= resEnd else { return nil }
                let size = u32(j)
                j += 4
                guard j + size <= resEnd else { return nil }
                if !metadataResources.contains(id) {
                    res[id, default: []].append(Data(bytes: p + i, count: j + size - i))
                }
                j += size
                if size % 2 == 1 { j += 1 }
                i = j
            }
            guard i == resEnd || i == resEnd + 1 else { return nil }
            return Layout(colorMode: 0..<resStart, tail: resEnd..<n, resources: res)
        }
    }

    /// true = both files hold byte-for-byte the same picture (and every non-metadata resource);
    /// false = something besides the metadata changed; nil = can't tell (not a PSD this check reads).
    static func samePicture(_ a: String, _ b: String) -> Bool? {
        guard let da = try? Data(contentsOf: URL(fileURLWithPath: a), options: .alwaysMapped),
            let db = try? Data(contentsOf: URL(fileURLWithPath: b), options: .alwaysMapped) else { return nil }
        return samePicture(da, db)
    }

    static func samePicture(_ da: Data, _ db: Data) -> Bool? {
        guard let d = difference(da, db) else { return nil }
        return d.isEmpty
    }

    /// "" = the same picture; otherwise which part differs (ASCII, no names: it goes into the log);
    /// nil = can't tell.
    static func difference(_ da: Data, _ db: Data) -> String? {
        guard let la = layout(da), let lb = layout(db) else { return nil }
        if la.colorMode.count != lb.colorMode.count { return "the header or colour mode data" }
        if la.tail.count != lb.tail.count { return "the layers and picture data (size)" }
        for k in Set(la.resources.keys).union(lb.resources.keys).sorted() where la.resources[k] != lb.resources[k] {
            return "image resource \(k)" + (k == 1039 ? " (colour profile)" : "")
        }
        return da.withUnsafeBytes { (pa: UnsafePointer<UInt8>) -> String in
            db.withUnsafeBytes { (pb: UnsafePointer<UInt8>) -> String in
                // The header's channels/size/depth/mode and the colour data; then layers and pixels.
                if memcmp(pa, pb, la.colorMode.count) != 0 { return "the header or colour mode data" }
                if memcmp(pa + la.tail.lowerBound, pb + lb.tail.lowerBound, la.tail.count) != 0 { return "the layers and picture data" }
                return ""
            }
        }
    }

    static func difference(_ a: String, _ b: String) -> String? {
        guard let da = try? Data(contentsOf: URL(fileURLWithPath: a), options: .alwaysMapped),
            let db = try? Data(contentsOf: URL(fileURLWithPath: b), options: .alwaysMapped) else { return nil }
        return difference(da, db)
    }
}

extension PSDImageCheck {
    /// A small RGB PSD for the self-tests: 2x2 pixels, an ICC resource, an XMP resource (and IPTC).
    static func sample(xmp: String, iptc: Bool = false, pixel: UInt8, icc: UInt8 = 0x01, exif: [UInt8] = [0x4d, 0x4d, 0, 0x2a, 0, 0, 0, 8]) -> Data {
        var d = Data()
        func u16(_ v: Int) { d.append(UInt8(v >> 8 & 0xff)); d.append(UInt8(v & 0xff)) }
        func u32(_ v: Int) { u16(v >> 16 & 0xffff); u16(v & 0xffff) }
        func resource(_ id: Int, _ body: Data, into r: inout Data) {
            r.append(contentsOf: Array("8BIM".utf8))
            r.append(UInt8(id >> 8)); r.append(UInt8(id & 0xff))
            r.append(contentsOf: [0, 0])                                   // empty name, padded
            let n = body.count
            r.append(contentsOf: [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)])
            r.append(body)
            if n % 2 == 1 { r.append(0) }
        }
        d.append(contentsOf: Array("8BPS".utf8)); u16(1); d.append(contentsOf: [UInt8](repeating: 0, count: 6))
        u16(3); u32(2); u32(2); u16(8); u16(3)                            // 3 channels, 2x2, 8-bit, RGB
        u32(0)                                                             // no colour mode data
        var r = Data()
        resource(1039, Data([0, 0, 0, icc, 7]), into: &r)                 // "ICC profile"
        resource(1058, Data(exif), into: &r)                              // "EXIF data 1"
        resource(1060, Data(xmp.utf8), into: &r)
        if iptc { resource(1028, Data([0x1c, 0x02, 0x78, 0x00, 0x01, 0x41]), into: &r) }
        u32(r.count); d.append(r)
        u32(0)                                                             // no layers
        u16(0)                                                             // raw picture data
        d.append(contentsOf: [UInt8](repeating: pixel, count: 12))
        d.append(contentsOf: [UInt8](repeating: 0x10, count: 40))          // padding so a cut can be made
        return d
    }
}

/// The pictures PhotoLab checks itself after a metadata write (instead of ExifTool's picture hash).
enum NativePictureCheck {
    static func handles(_ path: String) -> Bool { return JPEGImageCheck.isJPEG(path) || PSDImageCheck.isPSD(path) }

    static func samePicture(_ a: String, _ b: String) -> Bool? {
        if PSDImageCheck.isPSD(a) { return PSDImageCheck.samePicture(a, b) }
        return JPEGImageCheck.samePicture(a, b)
    }
}
