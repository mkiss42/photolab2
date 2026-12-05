// UpdateCheck.swift  (PhotoLab alpha.108, user)
// The rules behind PhotoLab's own updates, without any I/O (so they are tested by --selfcheck, T-SAFE-105):
// - an update is a file "PhotoLab-<version>.zip" (the CI build's update artifact) dropped in the
//   "PhotoLabApp" folder of the update path (Settings > Updates);
// - versions are compared as semantic versions (1.0.0-alpha.9 < 1.0.0-alpha.10 < 1.0.0 < 1.0.1);
// - only a NEWER version is offered (no rollbacks: the user installs an older one by hand);
// - a file counts only once its size and date stayed the same between two looks (not while it is
//   still being copied to the share).
// The App layer (Updater) does the looking, copying, checking and installing.

import Foundation

/// A version such as "1.0.0" or "1.0.0-alpha.108".
struct AppVersion: Comparable, CustomStringConvertible {
    let core: [Int]
    let pre: [String]
    let text: String

    var description: String { return text }

    private static func isDigits(_ s: Substring) -> Bool {
        if s.isEmpty { return false }
        for u in s.unicodeScalars where !(u.value >= 48 && u.value <= 57) { return false }
        return true
    }

    private static func isWord(_ s: Substring) -> Bool {
        if s.isEmpty { return false }
        for u in s.unicodeScalars {
            let v = u.value
            if !((v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)) { return false }
        }
        return true
    }

    init?(_ s: String) {
        guard !s.isEmpty, s.count <= 64 else { return nil }
        var main = Substring(s)
        var preText: Substring = ""
        if let dash = s.firstIndex(of: "-") {
            main = s[s.startIndex..<dash]
            preText = s[s.index(after: dash)...]
            if preText.isEmpty { return nil }
        }
        let parts = main.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard AppVersion.isDigits(p), p.count <= 6, let n = Int(p) else { return nil }
            nums.append(n)
        }
        var pre: [String] = []
        if !preText.isEmpty {
            for p in preText.split(separator: ".", omittingEmptySubsequences: false) {
                guard AppVersion.isWord(p) else { return nil }
                pre.append(String(p))
            }
        }
        core = nums
        self.pre = pre
        text = s
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool {
        return a.core == b.core && a.pre == b.pre
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<3 where a.core[i] != b.core[i] { return a.core[i] < b.core[i] }
        // A release is newer than any pre-release of the same numbers.
        if a.pre.isEmpty || b.pre.isEmpty { return !a.pre.isEmpty && b.pre.isEmpty }
        let n = min(a.pre.count, b.pre.count)
        for i in 0..<n where a.pre[i] != b.pre[i] {
            let x = a.pre[i], y = b.pre[i]
            let xn = isDigits(Substring(x)) ? Int(x) : nil, yn = isDigits(Substring(y)) ? Int(y) : nil
            switch (xn, yn) {
            case let (p?, q?): return p < q
            case (.some, .none): return true        // numbers sort before words
            case (.none, .some): return false
            default: return x < y
            }
        }
        return a.pre.count < b.pre.count
    }
}

enum UpdateDrop {
    /// Settings > Updates' default path (agreed with the user to be in the repository).
    static let defaultRoot = "/Volumes/Stills/Z_SOFTWARE"
    /// The folder under the update path where builds are dropped.
    static let folderName = "PhotoLabApp"
    static let prefix = "PhotoLab-"
    static let suffix = ".zip"

    static func folder(root: String) -> String {
        var r = root
        while r.count > 1 && r.hasSuffix("/") { r.removeLast() }
        return r + "/" + folderName
    }

    static func fileName(for version: String) -> String { return prefix + version + suffix }

    /// "PhotoLab-1.0.0-alpha.108.zip" -> its version; anything else (a copy " (1)", a download in
    /// progress, Apple's "._" files, other apps) -> nil.
    static func version(ofFileName n: String) -> AppVersion? {
        guard n.hasPrefix(prefix), n.hasSuffix(suffix), n.count > prefix.count + suffix.count else { return nil }
        let v = String(n.dropFirst(prefix.count).dropLast(suffix.count))
        return AppVersion(v)
    }

    /// The newest update file in a folder listing that is newer than `current`, or nil.
    static func newest(_ names: [String], newerThan current: AppVersion) -> (name: String, version: AppVersion)? {
        var best: (name: String, version: AppVersion)?
        for n in names {
            guard let v = version(ofFileName: n), current < v else { continue }
            if let b = best, !(b.version < v) { continue }
            best = (n, v)
        }
        return best
    }

    /// What one look saw of a file.
    struct Seen: Equatable {
        let name: String
        let size: Int64
        let modified: Double
    }

    /// Ready when the same file was seen twice with the same size and date (and is not empty).
    static func isSettled(previous: Seen?, now: Seen) -> Bool {
        guard let p = previous else { return false }
        return p == now && now.size > 0
    }

    /// alpha.116: what an unpacked update holds. GitHub wraps every artifact in a zip of its own, so the
    /// file the user downloads is a zip holding PhotoLab-<version>.zip holding PhotoLab.app: one zip
    /// inside is unpacked once more. Apple's "__MACOSX" and dot files are ignored.
    enum Inside: Equatable {
        case app(String)
        case zip(String)
        case bad
    }

    static func inside(_ names: [String]) -> Inside {
        let real = names.filter { !$0.hasPrefix(".") && $0 != "__MACOSX" }
        let apps = real.filter { $0.hasSuffix(".app") }
        let zips = real.filter { $0.lowercased().hasSuffix(".zip") }
        if apps.count == 1 { return .app(apps[0]) }
        if apps.isEmpty && zips.count == 1 { return .zip(zips[0]) }
        return .bad
    }

    /// "10.13" / "11.0" / "12.0.1" -> (major, minor, patch).
    static func systemVersion(_ s: String) -> (Int, Int, Int)? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 1 && parts.count <= 3 else { return nil }
        var n: [Int] = []
        for p in parts {
            guard let v = Int(p), v >= 0 else { return nil }
            n.append(v)
        }
        while n.count < 3 { n.append(0) }
        return (n[0], n[1], n[2])
    }

    /// Does a Mac on `system` meet `minimum`?
    static func systemMeets(_ system: (Int, Int, Int), minimum: (Int, Int, Int)) -> Bool {
        if system.0 != minimum.0 { return system.0 > minimum.0 }
        if system.1 != minimum.1 { return system.1 > minimum.1 }
        return system.2 >= minimum.2
    }
}
