// PhotoSort.swift
// alpha.35 (user): Photography mode has its own sort order, as in Photo Mechanic - not the list
// view's. Default: by filename, in natural order (DSC_2 before DSC_10). Folders stay first, by name.
// Ties (and pictures whose detail is not known yet) go by filename.

import Foundation

enum PhotoSortKey: String {
    case filename, captureTime, fileDate, rating, colorClass, fileType, fileSize

    static let all: [PhotoSortKey] = [.filename, .captureTime, .fileDate, .rating, .colorClass, .fileType, .fileSize]

    var title: String {
        switch self {
        case .filename: return "Filename"
        case .captureTime: return "Capture Time"
        case .fileDate: return "File Date"
        case .rating: return "Rating"
        case .colorClass: return "Color Class"
        case .fileType: return "File Type"
        case .fileSize: return "File Size"
        }
    }

    /// Sorting by it uses the pictures' details (read in the background).
    var needsFacts: Bool { return self == .captureTime || self == .rating || self == .colorClass }
}

enum PhotoSort {
    /// Natural filename order (numbers by value, case-insensitive, as the Finder).
    static func nameLess(_ a: String, _ b: String) -> Bool {
        let r = a.localizedStandardCompare(b)
        return r == .orderedSame ? a < b : r == .orderedAscending
    }

    /// EXIF "2026:11:29 14:05:09" (or ISO-like) -> sortable "20261129140509"; nil if unreadable.
    static func captureKey(_ s: String?) -> String? {
        guard let s = s else { return nil }
        let digits = s.filter { $0 >= "0" && $0 <= "9" }
        return digits.count >= 8 ? String(digits.prefix(14)) : nil
    }

    /// `entries` in the chosen order. `facts` may be incomplete: pictures without the detail come
    /// after those with it (either direction), by filename.
    static func sorted(_ entries: [FileEntry], by key: PhotoSortKey, descending: Bool,
                       facts: [String: PhotoFacts]) -> [FileEntry] {
        let folders = entries.filter { $0.isFolderLike }.sorted { nameLess($0.name, $1.name) }
        let files = entries.filter { !$0.isFolderLike }
        func value(_ e: FileEntry) -> String? {
            switch key {
            case .filename: return nil
            case .captureTime:
                return captureKey(facts[e.path]?.dateTaken)
            case .fileDate: return String(format: "%020.3f", e.modified)
            case .rating:
                guard let r = facts[e.path]?.rating else { return nil }
                return String(format: "%02d", r + 1)          // -1 (rejected) sorts below no rating
            case .colorClass:
                guard let c = facts[e.path]?.colorClass, c > 0 else { return nil }
                return String(format: "%02d", c)
            case .fileType: return Paths.fileExtension(e.name).lowercased()
            case .fileSize: return String(format: "%020lld", e.size)
            }
        }
        let keyed = files.map { ($0, value($0)) }
        let ordered = keyed.sorted { x, y in
            switch (x.1, y.1) {
            case let (a?, b?) where a != b: return descending ? a > b : a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                // Same value (or the filename order itself).
                return key == .filename && descending ? nameLess(y.0.name, x.0.name) : nameLess(x.0.name, y.0.name)
            }
        }
        return folders + ordered.map { $0.0 }
    }
}
