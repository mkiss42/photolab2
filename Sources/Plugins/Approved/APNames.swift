// APNames.swift - Approved plugin: approval names, the Special Instructions text, Photoshop file headers and
// PSB <-> flat PSD twins (as the Approved app's names.py, psdio.read_header and twins.py). Read-only.

import Foundation

enum APNames {
    /// "_XX Appd" at the end of a name's stem (1-6 characters, no underscore or space).
    static func hasApprovalSuffix(_ name: String) -> Bool { return suffixRange(AP.stem(name)) != nil }

    private static func suffixRange(_ stem: String) -> Range<String.Index>? {
        guard let r = stem.range(of: "_[^_\\s]{1,6} Appd$", options: [.regularExpression, .caseInsensitive]) else { return nil }
        return r
    }

    static func validInitials(_ s: String) -> Bool {
        guard (1...6).contains(s.count), !s.contains(" "), !s.contains("_") else { return false }
        return s.range(of: "[\\\\/:\\x00-\\x1f*?\"<>|]", options: .regularExpression) == nil
    }

    static func suffix(_ initials: String) -> String { return "_\(initials) Appd" }

    static func approvedName(_ name: String, _ initials: String) throws -> String {
        if hasApprovalSuffix(name) { throw APError("\(name) already has an approval suffix.") }
        return AP.stem(name) + suffix(initials) + AP.dotExt(name)
    }

    static func originalName(_ name: String) -> String {
        var stem = AP.stem(name)
        if let r = suffixRange(stem) { stem.removeSubrange(r) }
        return stem + AP.dotExt(name)
    }

    /// "2025-10-23" -> "10/23/2025"
    static func mdy(_ iso: String) -> String {
        let p = iso.split(separator: "-")
        guard p.count == 3 else { return iso }
        return "\(p[1])/\(p[2])/\(p[0])"
    }

    /// "Approved by [Terminal] for [Property] on [MM/DD/YYYY]." plus the Notes on a new line.
    static func approvalText(terminal: String, property: String, date: String, notes: String) -> String {
        var t = "Approved by \(AP.strip(terminal)) for \(AP.strip(property)) on \(mdy(date))."
        let n = AP.strip(notes.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        if !n.isEmpty { t += "\n" + n }
        return t
    }

    /// The type Approved works with: psd, psb, pdf, jpg (jpeg too), or the extension.
    static func kind(_ name: String) -> String {
        let e = AP.ext(name)
        return e == "jpeg" ? "jpg" : e
    }

    // MARK: Photoshop header

    struct Header { var valid = false; var isPSB = false; var width = 0; var height = 0; var depth = 0; var error = "" }

    static func header(_ path: String) -> Header {
        var h = Header()
        guard let f = FileHandle(forReadingAtPath: path) else { h.error = "can't be read"; return h }
        defer { f.closeFile() }
        let d = [UInt8](f.readData(ofLength: 26))
        guard d.count == 26, d[0] == 0x38, d[1] == 0x42, d[2] == 0x50, d[3] == 0x53 else { h.error = "not a Photoshop file"; return h }
        let v = Int(d[4]) << 8 | Int(d[5])
        guard v == 1 || v == 2 else { h.error = "unknown Photoshop version \(v)"; return h }
        func u32(_ o: Int) -> Int { return Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3]) }
        h.valid = true
        h.isPSB = v == 2
        h.height = u32(14)
        h.width = u32(18)
        h.depth = Int(d[22]) << 8 | Int(d[23])
        return h
    }

    // MARK: twins

    /// The shared part of a twin pair's names: extension, approval suffix and a "Flat" ending removed, lower case.
    static func baseStem(_ name: String) -> String {
        var stem = AP.stem(originalName(AP.base(name)))
        if let r = stem.range(of: "[ _-]?flat(tened)?$", options: [.regularExpression, .caseInsensitive]), r.lowerBound > stem.startIndex {
            stem.removeSubrange(r)
        }
        return AP.strip(stem).lowercased()
    }

    /// {state: found|missing|ambiguous|none, twin, message, invalid}.
    static func summary(_ found: [Any], _ shown: [String], _ invalid: [String], wantExt: String, owner: String) -> J {
        let kind = wantExt == "psd" ? "flat PSD" : "PSB"
        if found.count == 1 { return ["state": "found", "twin": found[0], "invalid": invalid] }
        if found.count > 1 {
            return ["state": "ambiguous", "twin": NSNull(), "candidates": found, "invalid": invalid,
                    "message": "More than one possible \(kind) twin for \(owner): \(shown.joined(separator: ", ")). Keep only one in the folder (or rename the others), then search again."]
        }
        var msg = "No \(kind) twin was found next to \(owner)."
        if !invalid.isEmpty { msg += " (Not usable: \(invalid.joined(separator: "; ")).)" }
        return ["state": "missing", "twin": NSNull(), "invalid": invalid, "message": msg]
    }

    /// For a PSB on disk: its flat PSD twin in the same folder. For a PSD: the PSB it is the flat twin of
    /// (state "none" = an ordinary PSD). Reads the folder and the candidates' headers only.
    static func localTwin(_ path: String) -> J {
        let folder = AP.dir(path), nm = AP.base(path)
        let isPSB = AP.ext(nm) == "psb"
        let want = isPSB ? "psd" : "psb"
        let key = baseStem(nm)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            return ["state": "missing", "twin": NSNull(), "invalid": [String](), "message": "The folder of \(nm) can't be read."]
        }
        var found: [Any] = [], shown: [String] = [], invalid: [String] = []
        for n in names.sorted(by: { $0.lowercased() < $1.lowercased() }) {
            if n.hasPrefix(".") || AP.ext(n) != want || baseStem(n) != key { continue }
            let p = AP.join(folder, n)
            guard let i = AP.lstat(p), i.isFile, !i.isLink else { invalid.append("\(n) is a link or not a file"); continue }
            if want == "psd" {
                let h = header(p)
                if !h.valid { invalid.append("\(n) isn't a valid Photoshop file"); continue }
                if h.isPSB { invalid.append("\(n) is really a PSB with a .psd name"); continue }
            }
            found.append(p)
            shown.append(n)
        }
        if !isPSB && found.isEmpty { return ["state": "none", "twin": NSNull(), "invalid": invalid] }
        return summary(found, shown, invalid, wantExt: want, owner: nm)
    }
}
