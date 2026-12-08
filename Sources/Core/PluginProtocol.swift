// PluginProtocol.swift
// Plugins (P23, alpha.53): what PhotoLab and a plugin program both compile - the protocol version, the
// manifest and the JSON-lines framing (docs/PROTOCOL.md section 2). Kept small and dependency-free:
// plugins build it into their own executable, so PhotoLab and a plugin built months apart still agree
// on the format. Read-only (no file changes).

import Foundation

enum PluginProtocol {
    /// The protocol PhotoLab speaks. A newer PhotoLab keeps answering every older version it lists in
    /// `supported`, so plugins built for an earlier PhotoLab keep working.
    static let version = 5
    /// alpha.57: protocol 3 adds what PhotoLab hands a plugin (run inputs: folder + selection; host.selection,
    /// host.picture, host.meta.read). A plugin made for protocol 2 keeps working unchanged.
    /// alpha.110: protocol 4 adds a plugin's own working file (host.files.writeState) and PhotoLab's
    /// variables (host.template.render, host.template.menu). Plugins made for 2 and 3 keep working.
    /// alpha.132: protocol 5 (the Approved plugin) adds host.files.find, host.archives.find, host.files.download
    /// and a star rating in host.meta.write items. Plugins made for 2-4 keep working.
    static let supported: ClosedRange<Int> = 2...5
    /// alpha.110: the working files a plugin may have PhotoLab save and replace whole (host.files.writeState).
    static let workingFileExtensions: Set<String> = ["instabinder"]
    static let fileExtension = "photolabplugin"
    static let manifestName = "plugin.json"
    /// One message at most (a line).
    static let maxLine = 16 * 1024 * 1024

    /// Contents/Resources/plugin.json of a .photolabplugin bundle.
    struct Manifest {
        let id: String          // reverse-DNS, unique (e.g. com.smp.photolab.plugin.turnoverqc)
        let name: String        // shown under the icon
        let version: String
        let proto: Int          // the protocol version it was built for
        let executable: String  // in Contents/MacOS
        let icon: String?       // in Contents/Resources (png or icns)
        let summary: String
        /// alpha.118: file extensions (lower case, no dot) the plugin opens when such a file is double-clicked in
        /// PhotoLab or Finder (InstaBinder: "instabinder"). The files arrive in "run"'s inputs as "open".
        let opens: [String]

        init?(json: [String: Any]) {
            guard let id = json["id"] as? String, !id.isEmpty, let name = json["name"] as? String, !name.isEmpty,
                let exe = json["executable"] as? String, !exe.isEmpty, !exe.contains("/") else { return nil }
            self.id = id
            self.name = name
            self.version = (json["version"] as? String) ?? "?"
            self.proto = (json["protocol"] as? NSNumber)?.intValue ?? 0
            self.executable = exe
            let ic = json["icon"] as? String
            self.icon = (ic?.contains("/") ?? false) ? nil : ic
            self.summary = (json["summary"] as? String) ?? ""
            self.opens = (json["opens"] as? [String] ?? []).map { $0.lowercased() }.filter { !$0.isEmpty && !$0.contains("/") && !$0.contains(".") }
        }

        var json: [String: Any] {
            var d: [String: Any] = ["id": id, "name": name, "version": version, "protocol": proto, "executable": executable, "summary": summary]
            if let i = icon { d["icon"] = i }
            if !opens.isEmpty { d["opens"] = opens }
            return d
        }

        /// nil = PhotoLab can run it; else why not.
        var incompatibility: String? {
            if PluginProtocol.supported.contains(proto) { return nil }
            return proto > PluginProtocol.version
                ? "it needs a newer PhotoLab (plugin protocol \(proto), this PhotoLab speaks \(PluginProtocol.version))"
                : "it was made for an old plugin protocol (\(proto)) this PhotoLab no longer speaks"
        }
    }

    static func readManifest(bundle: String) -> Manifest? {
        let p = (bundle as NSString).appendingPathComponent("Contents/Resources/" + manifestName)
        guard let d = FileManager.default.contents(atPath: p),
            let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] else { return nil }
        return Manifest(json: j)
    }

    /// One message as a line (JSON without newlines inside, then "\n").
    static func encode(_ obj: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(obj), var d = try? JSONSerialization.data(withJSONObject: obj, options: []) else { return nil }
        d.append(0x0A)
        return d
    }

    /// Splits a byte stream into messages; a line that isn't a JSON object is skipped (counted).
    final class LineReader {
        private var buffer = Data()
        private(set) var skipped = 0
        private(set) var overflow = false

        func feed(_ data: Data) -> [[String: Any]] {
            buffer.append(data)
            var out: [[String: Any]] = []
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                if line.isEmpty { continue }
                if let o = (try? JSONSerialization.jsonObject(with: line, options: [])) as? [String: Any] { out.append(o) } else { skipped += 1 }
            }
            if buffer.count > PluginProtocol.maxLine { buffer.removeAll(); overflow = true; skipped += 1 }
            return out
        }
    }

    /// Error codes (E-PLUGIN-n): what went wrong between PhotoLab and a plugin.
    enum Code {
        static let unknownMethod = "E-PLUGIN-1"
        static let badParams = "E-PLUGIN-2"
        static let refused = "E-PLUGIN-3"
        static let failed = "E-PLUGIN-4"
        static let timeout = "E-PLUGIN-5"
        static let gone = "E-PLUGIN-6"
        static let cancelled = "E-PLUGIN-7"
    }

    /// A line a plugin wrote to its error output, as it may go into PhotoLab's log (ASCII, no file or
    /// folder names: anything that looks like a path becomes <path>; at most 160 characters).
    static func safeLogLine(_ s: String) -> String {
        var out = ""
        var skipping = false
        for u in s.unicodeScalars {
            if skipping {
                if u == " " || u == "\t" || u == "\"" || u == "'" || u == ")" || u == "," { skipping = false; out.unicodeScalars.append(u) }
                continue
            }
            if u == "/" || u == "~" {
                out += "<path>"
                skipping = true
                continue
            }
            out.unicodeScalars.append(u.isASCII && u.value >= 32 ? u : "?")
        }
        return out.count > 160 ? String(out.prefix(157)) + "..." : out
    }

    /// The ExifTool arguments a plugin may ask PhotoLab to READ with (host.exif.read): nothing that writes.
    static let exifReadArgs: Set<String> = ["-json", "-j", "-struct", "-G1", "-G", "-a", "-XMP:all", "-IPTC:all", "-EXIF:all",
                                            "-fast", "-fast2", "-n", "-q", "-l"]
    static func exifArgsAllowed(_ args: [String]) -> Bool {
        for a in args {
            if exifReadArgs.contains(a) { continue }
            // A grouped tag to read ("-XMP-dc:Subject"): letters, digits, ':' and '-' only, with a ':' (so no
            // ExifTool option such as -o, -w or -tagsFromFile, and no '=' / '<' / '>' assignment, gets through).
            guard a.hasPrefix("-"), a.count > 2, a.contains(":") else { return false }
            for u in a.dropFirst().unicodeScalars where !(CharacterSet.alphanumerics.contains(u) || u == ":" || u == "-") { return false }
        }
        return true
    }
}
