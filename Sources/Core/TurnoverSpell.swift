// TurnoverSpell.swift
// Turnover QC (alpha.47): offline spell checking, ported from the Turnover QC app (TQCSpell): the
// bundled word list, the app's custom dictionary (shared: the app's custom_dictionary.txt) and, when
// the app sets it, the macOS spell checker. Reading only here (adding a word comes with the fixes).

import Foundation

final class TQCSpell {
    /// Asks the macOS spell checker about a batch of words: {misspelled: guesses}; words it knows are
    /// left out. nil = not available (set by the app; it needs AppKit).
    var systemCheck: (([String]) -> [String: [String]]?)?

    private let words: Set<String>
    private var byInitial: [String: [String]] = [:]
    private var custom = Set<String>()
    private let lock = NSLock()
    let customPath: String

    var wordCount: Int { return words.count }

    /// `wordList`: one word per line (lower case). `customPath`: the custom dictionary to read.
    init(wordList: String?, customPath: String = TQCSettings.customDictionaryPath) {
        self.customPath = customPath
        var w = Set<String>()
        if let p = wordList, let text = try? String(contentsOfFile: p, encoding: .utf8) {
            for l in text.components(separatedBy: "\n") where !l.isEmpty { w.insert(l) }
        }
        words = w
        for x in w { byInitial[String(x.prefix(1)), default: []].append(x) }
        if let c = try? String(contentsOfFile: customPath, encoding: .utf8) {
            for l in c.components(separatedBy: "\n") {
                let t = TQC.strip(l).lowercased()
                if !t.isEmpty { custom.insert(t) }
            }
        }
    }

    /// Words of a text (letters incl. accented, with ' inside).
    static func tokenize(_ text: String) -> [String] {
        guard !text.isEmpty, let rx = TQC.regex("[A-Za-z\\u00C0-\\u024F][A-Za-z\\u00C0-\\u024F'\\u2019]*") else { return [] }
        let ns = text as NSString
        return rx.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)).map {
            TQC.stripChars(ns.substring(with: $0.range).replacingOccurrences(of: "\u{2019}", with: "'"), "'")
        }
    }

    /// Learned in this session only.
    func rememberLocally(_ word: String) {
        lock.lock(); custom.insert(word.lowercased()); lock.unlock()
    }

    /// alpha.49: "Add to dictionary" - kept for future jobs in the app's custom dictionary (shared with
    /// the Turnover QC app), written through `append` (AppFiles: only that file). False if not written.
    func addToDictionary(_ word: String, append: (String, String) -> Bool) -> Bool {
        let w = word.lowercased()
        lock.lock(); custom.insert(w); lock.unlock()
        return append(w + "\n", customPath)
    }

    private static func isUpperWord(_ w: String) -> Bool {
        let letters = w.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        return !letters.isEmpty && w == w.uppercased() && w != w.lowercased()
    }
    private static func hasUpperAfterFirst(_ w: String) -> Bool {
        return w.dropFirst().unicodeScalars.contains { CharacterSet.uppercaseLetters.contains($0) }
    }

    private func skip(_ w: String) -> Bool {
        if w.count < TQCConfig.spellMinWordLength { return true }
        if TQCSpell.isUpperWord(w) { return true }          // acronyms
        if TQCSpell.hasUpperAfterFirst(w) { return true }   // camelCase / brand names
        return false
    }

    private func known(_ w: String, trusted: Set<String>) -> Bool {
        let lw = w.lowercased()
        lock.lock()
        let inCustom = custom.contains(lw)
        let stem: String? = lw.hasSuffix("'s") ? String(lw.dropLast(2)) : nil
        let stemCustom = stem.map { custom.contains($0) } ?? false
        lock.unlock()
        if words.contains(lw) || inCustom || trusted.contains(lw) { return true }
        if let s = stem, words.contains(s) || trusted.contains(s) || stemCustom { return true }
        return false
    }

    /// {word: suggestions} (nil suggestions: worked out later, only if the user opens the word).
    func check(_ list: [String], trusted: Set<String>) -> [String: [String]?] {
        let t = Set(trusted.map { $0.lowercased() })
        let suspects = Array(Set(list.filter { !skip($0) && !known($0, trusted: t) })).sorted { $0.compare($1, options: .literal) == .orderedAscending }
        var result: [String: [String]?] = [:]
        if suspects.isEmpty { return result }
        let mac = TQCConfig.useMacSpellChecker ? systemCheck?(suspects) : nil
        for w in suspects {
            if let mac = mac {
                guard let g = mac[w] else { continue }          // macOS knows the word: not a typo
                result[w] = g.isEmpty ? .some(nil) : .some(g)
            } else {
                result[w] = .some(nil)
            }
        }
        return result
    }

    private static func edits1(_ w: String) -> [String] {
        let letters = Array("abcdefghijklmnopqrstuvwxyz'")
        let c = Array(w)
        var transposes: [String] = [], deletes: [String] = [], replaces: [String] = [], inserts: [String] = []
        for i in 0...c.count {
            let a = String(c[0..<i]), b = Array(c[i...])
            if b.count > 1 { transposes.append(a + String(b[1]) + String(b[0]) + String(b[2...])) }
            if !b.isEmpty { deletes.append(a + String(b[1...])) }
            for ch in letters {
                if !b.isEmpty { replaces.append(a + String(ch) + String(b[1...])) }
                inserts.append(a + String(ch) + String(b))
            }
        }
        return transposes + deletes + replaces + inserts
    }

    func suggestions(_ w: String) -> [String] {
        if w.isEmpty { return [] }
        let lw = w.lowercased()
        var res: [String] = []
        for e in TQCSpell.edits1(lw) where words.contains(e) && !res.contains(e) { res.append(e) }
        let lc = Array(lw)
        var swaps = Set<String>()
        if lc.count >= 2 {
            for i in 0..<(lc.count - 1) { swaps.insert(String(lc[0..<i]) + String(lc[i + 1]) + String(lc[i]) + String(lc[(i + 2)...])) }
        }
        let first = String(lw.prefix(1))
        res = res.enumerated().map { (i, x) -> (Int, Int, Double, Int, String) in
            (swaps.contains(x) ? 0 : 1, x.hasPrefix(first) ? 0 : 1, -TQC.ratio(lw, x), i, x)
        }.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            if a.1 != b.1 { return a.1 < b.1 }
            if a.2 != b.2 { return a.2 < b.2 }
            return a.3 < b.3
        }.map { $0.4 }
        let cands = (byInitial[first] ?? []).filter { abs($0.count - lw.count) <= 2 }
        res += TQC.closeMatches(lw, cands, 5, 0.75)
        if res.count < 3 {
            for (k, list) in byInitial where k != first {
                res += TQC.closeMatches(lw, list.filter { $0.count == lw.count }, 1, 0.85)
            }
        }
        let cap = w.unicodeScalars.first.map { CharacterSet.uppercaseLetters.contains($0) } ?? false
        var out: [String] = []
        for r in res {
            let x = cap && !r.isEmpty ? r.prefix(1).uppercased() + r.dropFirst() : r
            if !out.contains(x) { out.append(x) }
            if out.count >= 6 { break }
        }
        return out
    }
}
