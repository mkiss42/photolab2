// ClipTokenizer.swift  (PhotoLab P25: semantic search)
// CLIP's text tokenizer (OpenAI's simple_tokenizer.py / Hugging Face's CLIPTokenizer): byte-level BPE
// with "</w>" word ends, 49408 tokens. The merges come from clip-merges.txt (written by
// tools/clip/export_clip_text.py next to the text model); the vocabulary is built from them the way
// CLIP builds it. Text is cleaned as CLIP does without ftfy: spaces collapsed, lower case.
// CI checks the ids against Hugging Face's for a set of phrases (tools/clip/compare_text.py).

import Foundation

final class ClipTokenizer {
    static let contextLength = 77
    static let startToken = 49406
    static let endToken = 49407

    private let ranks: [String: Int]           // "a b" -> merge rank
    private let encoder: [String: Int]
    private let byteToChar: [String]           // 256 entries
    private var cache: [String: [Int]] = [:]
    private let lock = NSLock()
    private let pattern: NSRegularExpression

    /// `merges`: the lines of clip-merges.txt ("#version" line and empty lines are skipped). nil when
    /// they are not CLIP's (too few).
    init?(merges lines: [String]) {
        let pairs = lines.filter { !$0.hasPrefix("#version") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .prefix(49152 - 256 - 2)
            .compactMap { l -> (String, String)? in
                let p = l.split(separator: " ", omittingEmptySubsequences: true)
                return p.count == 2 ? (String(p[0]), String(p[1])) : nil
            }
        guard !pairs.isEmpty else { return nil }
        let table = ClipTokenizer.bytesToUnicode()
        byteToChar = table
        // The vocabulary lists the byte characters in CLIP's table order (printable ones first), not by byte value.
        let ordered = ClipTokenizer.tableOrder().map { table[$0] }
        var vocab = ordered
        vocab += ordered.map { $0 + "</w>" }
        vocab += pairs.map { $0.0 + $0.1 }
        vocab += ["<|startoftext|>", "<|endoftext|>"]
        var enc: [String: Int] = [:]
        for (i, v) in vocab.enumerated() where enc[v] == nil { enc[v] = i }
        encoder = enc
        var r: [String: Int] = [:]
        for (i, p) in pairs.enumerated() where r[p.0 + " " + p.1] == nil { r[p.0 + " " + p.1] = i }
        ranks = r
        guard let re = try? NSRegularExpression(
            pattern: "<\\|startoftext\\|>|<\\|endoftext\\|>|'s|'t|'re|'ve|'m|'ll|'d|[\\p{L}]+|[\\p{N}]|[^\\s\\p{L}\\p{N}]+",
            options: [.caseInsensitive]) else { return nil }
        pattern = re
    }

    convenience init?(mergesFile path: String) {
        guard let t = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        self.init(merges: t.components(separatedBy: "\n"))
    }

    /// The bytes in the order of CLIP's table (bytes_to_unicode's keys).
    static func tableOrder() -> [Int] {
        var bs = Array(33...126) + Array(161...172) + Array(174...255)
        for b in 0..<256 where !bs.contains(b) { bs.append(b) }
        return bs
    }

    /// CLIP's byte -> printable character table (bytes_to_unicode), indexed by byte value.
    static func bytesToUnicode() -> [String] {
        let bs = tableOrder()
        var cs = Array(bs.prefix(188))
        for n in 0..<(256 - 188) { cs.append(256 + n) }
        var out = [String](repeating: "", count: 256)
        for (i, b) in bs.enumerated() { out[b] = String(Character(Unicode.Scalar(UInt32(cs[i]))!)) }
        return out
    }

    static func clean(_ text: String) -> String {
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    /// Token ids of `text`, without start / end.
    func encode(_ text: String) -> [Int] {
        let t = ClipTokenizer.clean(text)
        var out: [Int] = []
        let ns = t as NSString
        for m in pattern.matches(in: t, options: [], range: NSRange(location: 0, length: ns.length)) {
            let piece = ns.substring(with: m.range)
            let mapped = piece.utf8.map { byteToChar[Int($0)] }.joined()
            out += bpe(mapped)
        }
        return out
    }

    /// The model's input: start, up to 75 tokens, end, then end-of-text padding to 77.
    func ids(_ text: String) -> [Int] {
        var ids = [ClipTokenizer.startToken] + encode(text).prefix(ClipTokenizer.contextLength - 2) + [ClipTokenizer.endToken]
        ids += [Int](repeating: ClipTokenizer.endToken, count: ClipTokenizer.contextLength - ids.count)
        return ids
    }

    private func bpe(_ token: String) -> [Int] {
        lock.lock()
        if let c = cache[token] { lock.unlock(); return c }
        lock.unlock()
        var word = token.unicodeScalars.map { String($0) }      // code points, as Python iterates
        guard !word.isEmpty else { return [] }
        word[word.count - 1] += "</w>"
        while word.count > 1 {
            var best: (rank: Int, at: Int)? = nil
            for i in 0..<(word.count - 1) {
                if let r = ranks[word[i] + " " + word[i + 1]], best == nil || r < best!.rank { best = (r, i) }
            }
            guard let b = best else { break }
            let first = word[b.at], second = word[b.at + 1]
            var merged: [String] = []
            var i = 0
            while i < word.count {
                if i < word.count - 1 && word[i] == first && word[i + 1] == second {
                    merged.append(first + second)
                    i += 2
                } else {
                    merged.append(word[i])
                    i += 1
                }
            }
            word = merged
        }
        let ids = word.compactMap { encoder[$0] }
        lock.lock(); cache[token] = ids; lock.unlock()
        return ids
    }
}
