// PluginSelfTest.swift - `PhotoLab --plugintest <plugin bundle>` (CI, alpha.53, P23): PhotoLab and a
// built plugin agree - its manifest reads and is compatible, the program starts, answers describe
// (name, protocol) and ends on shutdown; the ExifTool arguments a plugin may read with refuse writing.
// Nothing is changed.

import Foundation

enum PluginSelfTest {
    static func run(bundle: String) -> (text: String, failed: Int) {
        var lines: [String] = []
        var passed = 0, failed = 0
        func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1; lines.append("PASS \(code) \(what)") } else { failed += 1; lines.append("FAIL \(code) \(what) - \(detail)") }
        }
        let m = PluginProtocol.readManifest(bundle: bundle)
        check("T-PLUG-1", "the plugin's manifest reads, and this PhotoLab can run it", m != nil && m?.incompatibility == nil, m?.incompatibility ?? "no manifest")
        check("T-PLUG-2", "ExifTool reading arguments only (no -o, -w, -tagsFromFile, assignments)",
              PluginProtocol.exifArgsAllowed(["-struct", "-G1", "-a", "-XMP:all", "-IPTC:all", "-fast2", "-XMP-dc:Subject"])
                && !PluginProtocol.exifArgsAllowed(["-o"]) && !PluginProtocol.exifArgsAllowed(["-w"]) && !PluginProtocol.exifArgsAllowed(["-tagsFromFile"])
                && !PluginProtocol.exifArgsAllowed(["-XMP:all="]) && !PluginProtocol.exifArgsAllowed(["-XMP-dc:Subject<=x"]) && !PluginProtocol.exifArgsAllowed(["x.jpg"]))
        check("T-PLUG-5", "a plugin's error output goes into the log without file or folder names",
              PluginProtocol.safeLogLine("Fatal error: file /Volumes/Share/Job/A.jpg not found, see ~/x") == "Fatal error: file <path> not found, see <path>"
                && PluginProtocol.safeLogLine("caf\u{00E9} /a/b") == "caf? <path>", PluginProtocol.safeLogLine("Fatal error: file /Volumes/Share/Job/A.jpg not found, see ~/x"))
        guard let man = m else { lines.append("PASSED \(passed) FAILED \(failed)"); return (lines.joined(separator: "\n") + "\n", failed) }
        let exe = Paths.join(bundle, "Contents/MacOS/" + man.executable)
        let p = Process()
        p.launchPath = exe
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        let reader = PluginProtocol.LineReader()
        var got: [[String: Any]] = []
        let lock = NSLock()
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let ms = reader.feed(d)
            lock.lock(); got += ms; lock.unlock()
        }
        func wait(for id: Int, _ seconds: Double) -> [String: Any]? {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                lock.lock(); let hit = got.first { ($0["id"] as? Int) == id }; lock.unlock()
                if let h = hit { return h }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return nil
        }
        do { try p.run() } catch { check("T-PLUG-3", "the plugin program starts", false, "\(error)") }
        if p.isRunning {
            if let d = PluginProtocol.encode(["id": 1, "method": "describe", "params": ["protocol": PluginProtocol.version, "hostVersion": App.version]]) {
                inPipe.fileHandleForWriting.write(d)
            }
            let r = wait(for: 1, 20)?["result"] as? [String: Any]
            let proto = (r?["protocol"] as? NSNumber)?.intValue ?? 0
            check("T-PLUG-3", "the plugin starts and answers describe (its name, a protocol PhotoLab speaks)",
                  (r?["name"] as? String) == man.name && PluginProtocol.supported.contains(proto), "\(r ?? [:])")
            if let d = PluginProtocol.encode(["id": 2, "method": "shutdown", "params": [String: Any]()]) { inPipe.fileHandleForWriting.write(d) }
            _ = wait(for: 2, 5)
            let end = Date().addingTimeInterval(5)
            while p.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
            check("T-PLUG-4", "the plugin ends when PhotoLab asks", !p.isRunning)
            if p.isRunning { p.terminate() }
        }
        lines.append("PASSED \(passed) FAILED \(failed)")
        return (lines.joined(separator: "\n") + "\n", failed)
    }
}
