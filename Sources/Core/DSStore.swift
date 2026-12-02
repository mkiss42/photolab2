// DSStore.swift - alpha.84 (user): Global PhotoLab Mode starts from Finder's own Desktop arrangement.
// Reads the icon positions ("Iloc" records) Finder keeps in the Desktop folder's .DS_Store. Read only,
// never written. Platform-independent (T-SAFE-95, with a file made by `build` below).
//
// Format (Finder's "Bud1" buddy-allocator file): a header pointing at a block table; the "DSDB" block
// names the root of a B-tree of records; each record = file name (UTF-16), a 4-letter code ("Iloc") and
// a typed value ("blob": length + bytes; Iloc's blob = x, y of the icon's centre, then 8 bytes).

import Foundation

enum DSStore {
    /// File name -> icon centre (points, from the top-left of the window or Desktop).
    static func iconPositions(_ data: Data) -> [String: (x: Int, y: Int)] {
        var out: [String: (x: Int, y: Int)] = [:]
        guard let recs = records(data) else { return out }
        for r in recs where r.code == "Iloc" && r.type == "blob" && r.value.count >= 8 {
            let b = r.value
            let x = Int(Int32(bitPattern: u32(b, 0))), y = Int(Int32(bitPattern: u32(b, 4)))
            out[r.name] = (x, y)
        }
        return out
    }

    struct Record {
        let name: String
        let code: String
        let type: String
        let value: [UInt8]
    }

    static func records(_ data: Data) -> [Record]? {
        let b = [UInt8](data)
        guard b.count >= 36, u32(b, 0) == 1, String(bytes: b[4..<8], encoding: .ascii) == "Bud1" else { return nil }
        let rootOff = Int(u32(b, 8))
        // the block table (offsets are from byte 4 of the file)
        var p = rootOff + 4
        guard p + 8 <= b.count else { return nil }
        let count = Int(u32(b, p)); p += 8
        guard count >= 0 && count < 1_000_000 && p + count * 4 <= b.count else { return nil }
        var blocks: [UInt32] = []
        for i in 0..<count { blocks.append(u32(b, p + i * 4)) }
        p += ((count + 255) / 256) * 256 * 4
        guard p + 4 <= b.count else { return nil }
        let tocCount = Int(u32(b, p)); p += 4
        var dsdb: Int? = nil
        for _ in 0..<tocCount {
            guard p < b.count else { return nil }
            let n = Int(b[p]); p += 1
            guard p + n + 4 <= b.count else { return nil }
            let name = String(bytes: b[p..<(p + n)], encoding: .ascii) ?? ""
            p += n
            let v = Int(u32(b, p)); p += 4
            if name == "DSDB" { dsdb = v }
        }
        func block(_ id: Int) -> Int? {
            guard id >= 0 && id < blocks.count else { return nil }
            let addr = blocks[id]
            let off = Int(addr & ~UInt32(0x1F)) + 4
            return off < b.count ? off : nil
        }
        guard let d = dsdb, let db = block(d), db + 20 <= b.count else { return nil }
        let root = Int(u32(b, db))
        var out: [Record] = []
        var visited = 0
        func node(_ id: Int, _ depth: Int) -> Bool {
            visited += 1
            guard depth < 32, visited < 100_000, var q = block(id), q + 8 <= b.count else { return false }
            let next = Int(u32(b, q)); q += 4
            let n = Int(u32(b, q)); q += 4
            for _ in 0..<n {
                if next != 0 {
                    guard q + 4 <= b.count else { return false }
                    let child = Int(u32(b, q)); q += 4
                    if !node(child, depth + 1) { return false }
                }
                guard let (r, nq) = record(b, q) else { return false }
                out.append(r)
                q = nq
            }
            if next != 0 { return node(next, depth + 1) }
            return true
        }
        return node(root, 0) ? out : nil
    }

    private static func record(_ b: [UInt8], _ start: Int) -> (Record, Int)? {
        var q = start
        guard q + 4 <= b.count else { return nil }
        let len = Int(u32(b, q)); q += 4
        guard len >= 0 && len < 4096 && q + len * 2 + 8 <= b.count else { return nil }
        var units: [UInt16] = []
        for i in 0..<len { units.append(UInt16(b[q + i * 2]) << 8 | UInt16(b[q + i * 2 + 1])) }
        q += len * 2
        let name = String(decoding: units, as: UTF16.self)
        let code = String(bytes: b[q..<(q + 4)], encoding: .ascii) ?? ""
        let type = String(bytes: b[(q + 4)..<(q + 8)], encoding: .ascii) ?? ""
        q += 8
        var size: Int
        switch type {
        case "bool": size = 1
        case "long", "shor", "type": size = 4
        case "comp", "dutc": size = 8
        case "blob":
            guard q + 4 <= b.count else { return nil }
            size = Int(u32(b, q)); q += 4
        case "ustr":
            guard q + 4 <= b.count else { return nil }
            size = Int(u32(b, q)) * 2; q += 4
        default: return nil
        }
        guard size >= 0 && q + size <= b.count else { return nil }
        let v = Array(b[q..<(q + size)])
        return (Record(name: name, code: code, type: type, value: v), q + size)
    }

    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    /// A minimal .DS_Store holding Iloc records (one leaf) - for the self-check.
    static func build(_ positions: [(String, Int, Int)]) -> Data {
        func be(_ v: UInt32) -> [UInt8] { return [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        // leaf node
        var leaf: [UInt8] = be(0) + be(UInt32(positions.count))
        for (n, x, y) in positions.sorted(by: { $0.0.lowercased() < $1.0.lowercased() }) {
            let u = Array(n.utf16)
            leaf += be(UInt32(u.count))
            for c in u { leaf += [UInt8(c >> 8), UInt8(c & 0xFF)] }
            leaf += Array("Iloc".utf8) + Array("blob".utf8) + be(16)
            leaf += be(UInt32(bitPattern: Int32(x))) + be(UInt32(bitPattern: Int32(y))) + [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0]
        }
        // DSDB block: root node = block 2, levels 0, records, nodes 1, page size
        let dsdb: [UInt8] = be(2) + be(0) + be(UInt32(positions.count)) + be(1) + be(0x1000)
        // layout (offsets from byte 4): root table at 0x800, DSDB at 0x1000, leaf at 0x2000
        func addr(_ off: Int, _ log2: UInt32) -> UInt32 { return UInt32(off) | log2 }
        var table: [UInt8] = be(3) + be(0)
        table += be(addr(0x800, 11)) + be(addr(0x1000, 5)) + be(addr(0x2000, 13))
        table += [UInt8](repeating: 0, count: (256 - 3) * 4)
        table += be(1) + [4] + Array("DSDB".utf8) + be(1)
        var file = [UInt8](repeating: 0, count: 4 + 0x2000 + max(leaf.count, 32))
        let head: [UInt8] = be(1) + Array("Bud1".utf8) + be(0x800) + be(0x800) + be(0x800)
        file.replaceSubrange(0..<head.count, with: head)
        file.replaceSubrange((4 + 0x800)..<(4 + 0x800 + table.count), with: table)
        file.replaceSubrange((4 + 0x1000)..<(4 + 0x1000 + dsdb.count), with: dsdb)
        file.replaceSubrange((4 + 0x2000)..<(4 + 0x2000 + leaf.count), with: leaf)
        return Data(file)
    }
}
