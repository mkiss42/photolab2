// ServedShares.swift  (PhotoLab P21, PLAN.md section 7: server mode)
// The folders a Mac shares over SMB, as the other Macs see them: share name -> folder on this Mac.
// Read from `sharing -l` when the Mac allows it (it may need an administrator), else the folders
// picked in Window > Lab Network (share name = the folder's name, macOS's default).
// Read-only: nothing here changes a file.

import Foundation

struct ServedShare: Equatable {
    var name: String        // the SMB share name
    var path: String        // the folder on this Mac
}

enum ServedShares {
    /// `sharing -l` output -> the share points shared over SMB (smb block "shared: 1", or no
    /// "shared:" line at all). The smb block's own name wins over the record's name.
    static func parse(_ text: String) -> [ServedShare] {
        var out: [ServedShare] = []
        var name = "", path = "", smbName = "", inSMB = false, smbShared: Bool? = nil
        func flush() {
            if !path.isEmpty, smbShared != false {
                let n = smbName.isEmpty ? name : smbName
                if !n.isEmpty { out.append(ServedShare(name: n, path: path)) }
            }
            name = ""; path = ""; smbName = ""; inSMB = false; smbShared = nil
        }
        for raw in text.components(separatedBy: "\n") {
            let indented = raw.hasPrefix("\t") || raw.hasPrefix(" ")
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else {
                if line == "}" { inSMB = false }
                continue
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !indented && key == "name" { flush(); name = value; continue }
            if !indented && key == "path" { path = value; continue }
            if key == "smb" { inSMB = true; continue }
            if key == "afp" || key == "ftp" { inSMB = false; continue }
            if inSMB && key == "name" { smbName = value }
            if inSMB && key == "shared" { smbShared = value == "1" }
        }
        flush()
        return out
    }

    /// Picked folders -> shares named after them.
    static func fromFolders(_ folders: [String]) -> [ServedShare] {
        return folders.filter { !$0.isEmpty && $0 != "/" }.map { ServedShare(name: Paths.lastComponent($0), path: $0) }
    }

    /// A path another Mac named (share + below it) -> the file here; nil if not one of ours.
    /// Share names compare without case (SMB). `..` is refused by LabSharePath already.
    static func local(_ sp: LabSharePath, in shares: [ServedShare]) -> String? {
        let full = sp.rel.isEmpty ? sp.share : sp.share + "/" + sp.rel
        let parts = full.split(separator: "/").map(String.init)
        guard let first = parts.first, !parts.contains("..") && !parts.contains(".") else { return nil }
        guard let s = shares.first(where: { $0.name.lowercased() == first.lowercased() }) else { return nil }
        let rest = parts.dropFirst().joined(separator: "/")
        let path = rest.isEmpty ? s.path : s.path + "/" + rest
        // Review #15 (alpha.125): a link inside the shared folder must not lead out of it (what exists of the
        // path, links resolved, stays inside the shared folder's own real place).
        guard let root = Sys.realPath(s.path) else { return nil }
        var head = path, tail: [String] = []
        while Sys.realPath(head) == nil && head.count > s.path.count {
            tail.insert(Paths.lastComponent(head), at: 0)
            head = Paths.parent(head)
        }
        guard var real = Sys.realPath(head) else { return nil }
        for t in tail { real = Paths.join(real, t) }
        return Paths.isInside(real, root: root) ? path : nil
    }

    /// The same file? The other Mac sees it over SMB, whose dates may be rounded (100 ns or coarser).
    static func sameFile(size a: Int64, modified ma: Double, size b: Int64, modified mb: Double) -> Bool {
        return a == b && abs(ma - mb) < 0.002
    }
}
