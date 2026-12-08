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
        guard let d = difference(a, b) else { return nil }
        return d.isEmpty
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
        // Review #9 (alpha.124): a mapped file on a share (or a removable disk) crashes PhotoLab (SIGBUS) if
        // the share drops out or the file is cut short meanwhile; there the files are read in pieces.
        if IOLog.isNetworkPath(a) || IOLog.isNetworkPath(b) { return differenceInPieces(a, b) }
        guard let da = try? Data(contentsOf: URL(fileURLWithPath: a), options: .alwaysMapped),
            let db = try? Data(contentsOf: URL(fileURLWithPath: b), options: .alwaysMapped) else { return nil }
        return difference(da, db)
    }

    /// Review #9: the same answer as difference(Data, Data), reading the header and resources whole and the
    /// layers and picture in 1 MB pieces (nothing mapped).
    static func differenceInPieces(_ a: String, _ b: String) -> String? {
        guard let ha = head(a), let hb = head(b), let la = layout(ha.head), let lb = layout(hb.head) else { return nil }
        if la.colorMode.count != lb.colorMode.count { return "the header or colour mode data" }
        let tailA = ha.size - la.tail.lowerBound, tailB = hb.size - lb.tail.lowerBound
        if tailA != tailB { return "the layers and picture data (size)" }
        for k in Set(la.resources.keys).union(lb.resources.keys).sorted() where la.resources[k] != lb.resources[k] {
            return "image resource \(k)" + (k == 1039 ? " (colour profile)" : "")
        }
        if ha.head.prefix(la.colorMode.count) != hb.head.prefix(lb.colorMode.count) { return "the header or colour mode data" }
        guard let same = sameBytes(a, la.tail.lowerBound, b, lb.tail.lowerBound, tailA) else { return nil }
        return same ? "" : "the layers and picture data"
    }

    /// The header, colour mode data and image resources of a PSD file (read in three small reads), and the
    /// file's size. nil = not a file this check reads.
    static func head(_ path: String) -> (head: Data, size: Int)? {
        var e: Int32 = 0
        guard let st = Sys.statInfo(path, &e), st.isRegular else { return nil }
        let size = Int(st.size)
        func be32(_ d: Data, _ o: Int) -> Int { let b = [UInt8](d); return Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
        guard size >= 34, let h = FileOperations.readRange(path, 0, 30) else { return nil }
        let resStart = 30 + be32(h, 26)
        guard resStart + 4 <= size, let r = FileOperations.readRange(path, Int64(resStart), 4) else { return nil }
        let resEnd = resStart + 4 + be32(r, 0)
        guard resEnd <= size, let all = FileOperations.readRange(path, 0, resEnd) else { return nil }
        return (all, size)
    }

    /// `count` bytes of two files compared in 1 MB pieces (nil = one could not be read).
    static func sameBytes(_ a: String, _ offA: Int, _ b: String, _ offB: Int, _ count: Int) -> Bool? {
        let fa = open(a, O_RDONLY)
        if fa < 0 { return nil }
        defer { close(fa) }
        let fb = open(b, O_RDONLY)
        if fb < 0 { return nil }
        defer { close(fb) }
        let chunk = 1 << 20
        var ba = [UInt8](repeating: 0, count: chunk), bb = [UInt8](repeating: 0, count: chunk)
        func fill(_ fd: Int32, _ buf: inout [UInt8], _ want: Int, _ at: Int) -> Bool {
            var have = 0
            while have < want {
                let n = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + have, want - have, off_t(at + have)) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                have += n
            }
            return true
        }
        var done = 0
        while done < count {
            let want = min(chunk, count - done)
            guard fill(fa, &ba, want, offA + done), fill(fb, &bb, want, offB + done) else { return nil }
            if memcmp(ba, bb, want) != 0 { return false }
            done += want
        }
        return true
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
    static func handles(_ path: String) -> Bool { return JPEGImageCheck.isJPEG(path) || PSDImageCheck.isPSD(path) || PDFUpdateCheck.isPDF(path) }

    static func samePicture(_ a: String, _ b: String) -> Bool? {
        if PSDImageCheck.isPSD(a) { return PSDImageCheck.samePicture(a, b) }
        if PDFUpdateCheck.isPDF(a) { return PDFUpdateCheck.difference(a, b).map { $0.isEmpty } }
        return JPEGImageCheck.samePicture(a, b)
    }
}

/// alpha.132 (the Approved plugin writes Special Instructions and the rating into approved PDFs, as the Approved
/// app did): a PDF's metadata is written by ExifTool as an INCREMENTAL UPDATE - the new XMP is appended after the
/// file's last byte and the original stays byte for byte at the start (ExifTool can take the update off again with
/// PDF-update:all=). So the check is exact and needs no PDF parser: the original must be a prefix of the new file.
/// Anything else (a rewritten page, a changed byte anywhere in the original part) fails the write.
enum PDFUpdateCheck {
    static func isPDF(_ path: String) -> Bool { return Paths.fileExtension(path).lowercased() == "pdf" }

    /// "" = `after` is `before` with data appended (a valid update); a text = what differs; nil = unreadable.
    static func difference(_ before: String, _ after: String) -> String? {
        guard let a = FileHandle(forReadingAtPath: before) else { return nil }
        defer { a.closeFile() }
        guard let b = FileHandle(forReadingAtPath: after) else { return nil }
        defer { b.closeFile() }
        let head = a.readData(ofLength: 5)
        a.seek(toFileOffset: 0)
        guard head == Data("%PDF-".utf8) else { return nil }
        var offset: UInt64 = 0
        while true {
            let x = autoreleasepool { a.readData(ofLength: 4 << 20) }
            if x.isEmpty { break }
            let y = autoreleasepool { b.readData(ofLength: x.count) }
            if y.count < x.count { return "the new file is shorter than the original" }
            if x != y {
                var i = 0
                while i < x.count && x[x.startIndex + i] == y[y.startIndex + i] { i += 1 }
                return "the original part changed at byte \(offset + UInt64(i))"
            }
            offset += UInt64(x.count)
        }
        let tail = b.readData(ofLength: 1 << 20)
        if tail.isEmpty { return "" }                    // nothing appended: same file
        guard tail.range(of: Data("%%EOF".utf8)) != nil else { return "the appended update has no end marker" }
        return ""
    }

    static func difference(_ a: Data, _ b: Data) -> String? {
        guard a.count >= 5, a.prefix(5) == Data("%PDF-".utf8) else { return nil }
        guard b.count >= a.count else { return "the new file is shorter than the original" }
        if b.prefix(a.count) != a { return "the original part changed" }
        if b.count > a.count, b.suffix(from: b.startIndex + a.count).range(of: Data("%%EOF".utf8)) == nil { return "the appended update has no end marker" }
        return ""
    }
}
