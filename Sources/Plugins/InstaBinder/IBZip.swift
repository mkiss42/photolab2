// IBZip.swift - InstaBinder alpha.166: reading and writing zip packages (an IDML is one) in memory, for the
// Live Binder's combined IDML (IBIDML). Reading: the central directory, entries stored or deflated (raw DEFLATE,
// Apple's Compression framework, macOS 10.11+). Writing: "mimetype" first and stored (the IDML rule), the rest
// deflated. No zip64 (an IDML is far below 4 GB). Nothing here touches a file: the caller reads the bytes and
// PhotoLab writes the result (host.files.writeNew). Self-tested (T-IB-39).

import Foundation
import Compression

enum IBZip {
    // MARK: CRC-32 (the zip one)

    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for b in p { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFFFFFF
    }

    // MARK: Reading

    private static func u16(_ d: Data, _ o: Int) -> Int { return o + 1 < d.count ? Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 : 0 }
    private static func u32(_ d: Data, _ o: Int) -> Int { return u16(d, o) | u16(d, o + 2) << 16 }

    /// Every entry of a zip (name -> uncompressed bytes); nil when it isn't a zip this reads (damaged, encrypted, zip64).
    static func read(_ d: Data) -> [String: Data]? {
        guard d.count >= 22 else { return nil }
        // the end of central directory record, in the last 64 KB
        var eocd = -1
        var o = d.count - 22
        let lowest = max(0, d.count - 22 - 65535)
        while o >= lowest {
            if u32(d, o) == 0x06054b50 { eocd = o; break }
            o -= 1
        }
        guard eocd >= 0 else { return nil }
        let count = u16(d, eocd + 10), cdOffset = u32(d, eocd + 16)
        var out: [String: Data] = [:]
        var p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= d.count, u32(d, p) == 0x02014b50 else { return nil }
            let flags = u16(d, p + 8), method = u16(d, p + 10)
            let csize = u32(d, p + 20), usize = u32(d, p + 24)
            let nlen = u16(d, p + 28), xlen = u16(d, p + 30), clen = u16(d, p + 32)
            let local = u32(d, p + 42)
            guard p + 46 + nlen <= d.count, (flags & 1) == 0 else { return nil }
            let name = String(decoding: d.subdata(in: d.startIndex + p + 46 ..< d.startIndex + p + 46 + nlen), as: UTF8.self)
            p += 46 + nlen + xlen + clen
            if name.hasSuffix("/") { continue }
            guard local + 30 <= d.count, u32(d, local) == 0x04034b50 else { return nil }
            let start = local + 30 + u16(d, local + 26) + u16(d, local + 28)
            guard start + csize <= d.count else { return nil }
            let raw = d.subdata(in: d.startIndex + start ..< d.startIndex + start + csize)
            switch method {
            case 0: out[name] = raw
            case 8:
                guard let x = inflate(raw, size: usize) else { return nil }
                out[name] = x
            default: return nil
            }
        }
        return out
    }

    private static func inflate(_ src: Data, size: Int) -> Data? {
        if size == 0 { return Data() }
        var dst = Data(count: size)
        let n = dst.withUnsafeMutableBytes { (dp: UnsafeMutableRawBufferPointer) -> Int in
            src.withUnsafeBytes { (sp: UnsafeRawBufferPointer) -> Int in
                guard let db = dp.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    let sb = sp.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(db, size, sb, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? dst : nil
    }

    private static func deflate(_ src: Data) -> Data? {
        if src.isEmpty { return nil }
        let cap = src.count + src.count / 2 + 1024
        var dst = Data(count: cap)
        let n = dst.withUnsafeMutableBytes { (dp: UnsafeMutableRawBufferPointer) -> Int in
            src.withUnsafeBytes { (sp: UnsafeRawBufferPointer) -> Int in
                guard let db = dp.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    let sb = sp.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_encode_buffer(db, cap, sb, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0, n < src.count else { return nil }      // not smaller: stored instead
        return dst.prefix(n)
    }

    // MARK: Writing

    /// A zip of `entries` in this order (an IDML: "mimetype" first - it is always stored).
    static func write(_ entries: [(name: String, data: Data)]) -> Data {
        var out = Data(), cd = Data()
        func le16(_ v: Int, _ into: inout Data) { into.append(UInt8(v & 0xFF)); into.append(UInt8((v >> 8) & 0xFF)) }
        func le32(_ v: Int, _ into: inout Data) { le16(v & 0xFFFF, &into); le16((v >> 16) & 0xFFFF, &into) }
        // 1980-01-01 00:00 (a fixed date: the same content makes the same bytes)
        let dosTime = 0, dosDate = (0 << 9) | (1 << 5) | 1
        for e in entries {
            let name = Data(e.name.utf8)
            let crc = Int(crc32(e.data))
            let packed = e.name == "mimetype" ? nil : deflate(e.data)
            let method = packed == nil ? 0 : 8
            let body = packed ?? e.data
            let offset = out.count
            le32(0x04034b50, &out); le16(20, &out); le16(0, &out); le16(method, &out); le16(dosTime, &out); le16(dosDate, &out)
            le32(crc, &out); le32(body.count, &out); le32(e.data.count, &out); le16(name.count, &out); le16(0, &out)
            out.append(name)
            out.append(body)
            le32(0x02014b50, &cd); le16(20, &cd); le16(20, &cd); le16(0, &cd); le16(method, &cd); le16(dosTime, &cd); le16(dosDate, &cd)
            le32(crc, &cd); le32(body.count, &cd); le32(e.data.count, &cd); le16(name.count, &cd); le16(0, &cd); le16(0, &cd)
            le16(0, &cd); le16(0, &cd); le32(0, &cd); le32(offset, &cd)
            cd.append(name)
        }
        let cdOffset = out.count
        out.append(cd)
        le32(0x06054b50, &out); le16(0, &out); le16(0, &out); le16(entries.count, &out); le16(entries.count, &out)
        le32(cd.count, &out); le32(cdOffset, &out); le16(0, &out)
        return out
    }
}
