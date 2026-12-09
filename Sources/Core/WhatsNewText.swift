// WhatsNewText.swift - alpha.142 (user): the "What's new" note after an update, taken from docs/CHANGES.md (bundled
// in the app). Platform-independent: picks the sections newer than the version seen last and drops the testers'
// checklists.

import Foundation

struct WhatsNewSection: Equatable {
    var version: String
    var title: String
    var lines: [String]
}

enum WhatsNewText {
    /// The sections of CHANGES.md ("## <version> — <title>"), newest first as written.
    static func sections(_ markdown: String) -> [WhatsNewSection] {
        var out: [WhatsNewSection] = []
        var cur: WhatsNewSection?
        var inChecklist = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.replacingOccurrences(of: "\r", with: "")
            if line.hasPrefix("## ") {
                if let c = cur { out.append(c) }
                let head = String(line.dropFirst(3))
                var version = head, title = ""
                for sep in [" \u{2014} ", " - ", " \u{2013} "] {
                    if let r = head.range(of: sep) {
                        version = String(head[..<r.lowerBound])
                        title = String(head[r.upperBound...])
                        break
                    }
                }
                cur = WhatsNewSection(version: version.trimmingCharacters(in: .whitespaces), title: title.trimmingCharacters(in: .whitespaces), lines: [])
                inChecklist = false
                continue
            }
            guard cur != nil else { continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            // the testers' checklist ends the part shown ("Test checklist ...", "[ ] 1 ..." and what follows)
            if isChecklistStart(t) { inChecklist = true }
            if inChecklist { continue }
            cur?.lines.append(line)
        }
        if let c = cur { out.append(c) }
        return out.map { s in
            var l = s.lines
            while let f = l.first, f.trimmingCharacters(in: .whitespaces).isEmpty { l.removeFirst() }
            while let f = l.last, f.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
            return WhatsNewSection(version: s.version, title: s.title, lines: l)
        }
    }

    /// "Test checklist (5 minutes):", "**Test (5 minutes):**", "[ ] 1 ..." - where the testers' part begins.
    static func isChecklistStart(_ t: String) -> Bool {
        let l = t.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces).lowercased()
        return l.hasPrefix("test checklist") || l.hasPrefix("test (") || l.hasPrefix("test:") || l.hasPrefix("tests (") || t.hasPrefix("[ ]")
    }

    /// What to show after an update: the sections from `current` back to (not including) `seen`; at most `limit`.
    /// nil `seen` (first start) shows nothing; `current` not in the file shows nothing.
    static func since(_ all: [WhatsNewSection], seen: String?, current: String, limit: Int = 12) -> [WhatsNewSection] {
        guard let seen = seen, seen != current, let start = all.firstIndex(where: { $0.version == current }) else { return [] }
        var out: [WhatsNewSection] = []
        for s in all[start...] {
            if s.version == seen || out.count >= limit { break }
            out.append(s)
        }
        return out
    }
}
