// DLMac.swift - Deliver plugin (alpha.60): DLEnv on a Mac. Photoshop through osascript (the script on
// its input), Adobe DNG Converter as a program, every file change asked of PhotoLab.

import Foundation

final class DLMacEnv: DLEnv {
    let kit = PluginKit.shared
    private let lock = NSLock()
    private var running: Process?

    func exists(_ path: String) -> Bool { return FileManager.default.fileExists(atPath: path) }

    /// Runs a program; its input is `input`. (output, error text, exit status, timed out)
    func run(_ exe: String, _ args: [String], input: String?, timeout: Int) -> (String, String, Int32, Bool) {
        let p = Process()
        p.launchPath = exe
        p.arguments = args
        let inP = Pipe(), outP = Pipe(), errP = Pipe()
        p.standardInput = inP; p.standardOutput = outP; p.standardError = errP
        var out = Data(), err = Data()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { out = outP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { err = errP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        p.launch()
        lock.lock(); running = p; lock.unlock()
        if let i = input { inP.fileHandleForWriting.write(Data(i.utf8)) }
        inP.fileHandleForWriting.closeFile()
        let timedOut = g.wait(timeout: .now() + .seconds(timeout)) == .timedOut
        if timedOut { p.terminate() }
        p.waitUntilExit()
        lock.lock(); running = nil; lock.unlock()
        return (String(data: out, encoding: .utf8) ?? "", String(data: err, encoding: .utf8) ?? "", p.terminationStatus, timedOut)
    }

    func photoshop(_ script: String, app: String, timeout: Int) -> (answer: String?, error: String?) {
        let (out, err, status, timedOut) = run("/usr/bin/osascript", ["-"], input: DLScripts.appleScript(script, photoshop: app, timeout: timeout), timeout: timeout + 30)
        if timedOut { return (nil, "Photoshop did not finish within \(timeout / 60) minutes") }
        if status != 0 {
            if err.contains("-1743") { return (nil, "PhotoLab Deliver isn\u{2019}t allowed to control Photoshop (System Settings > Privacy & Security > Automation)") }
            if err.contains("-1728") || err.contains("-10814") || err.contains("Can\u{2019}t get application") || err.contains("Can't get application") {
                return (nil, "Photoshop could not be found on this Mac")
            }
            if err.contains("-1712") { return (nil, "Photoshop did not answer in time (is a dialog open in Photoshop?)") }
            return (nil, "Photoshop could not be asked: " + DLMacEnv.firstLine(err))
        }
        return (out, nil)
    }

    static func firstLine(_ s: String) -> String {
        let l = s.split(separator: "\n").first.map(String.init) ?? s
        return l.count > 200 ? String(l.prefix(200)) + "\u{2026}" : l
    }

    func dngConverter() -> String? {
        for app in DLScripts.dngConverterPaths {
            let exe = (app as NSString).appendingPathComponent(DLScripts.dngConverterExecutable)
            if FileManager.default.isExecutableFile(atPath: exe) { return exe }
        }
        return nil
    }

    func runDNG(_ exe: String, _ args: [String], timeout: Int) -> (status: Int32, error: String) {
        let (_, err, status, timedOut) = run(exe, args, input: nil, timeout: timeout)
        return (status, timedOut ? "it did not finish in time" : DLMacEnv.firstLine(err.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func makeFolders(_ paths: [String]) -> String? {
        let missing = paths.filter { !exists($0) }
        if missing.isEmpty { return nil }
        let r = kit.callAndWait("host.files.makeFolders", ["paths": missing], timeout: 120)
        return r.result == nil ? (r.message ?? "PhotoLab could not make it") : nil
    }

    func trash(_ paths: [String]) -> String? {
        let r = kit.callAndWait("host.files.trash", ["paths": paths], timeout: 600)
        guard let res = r.result else { return r.message ?? "PhotoLab did not answer" }
        let failed = res["failed"] as? [DJ] ?? []
        if failed.isEmpty { return nil }
        // A volume without a Trash: PhotoLab asks the user before deleting for good.
        let noTrash = failed.filter { ($0["noTrash"] as? NSNumber)?.boolValue == true }.compactMap { $0["path"] as? String }
        if noTrash.count == failed.count {
            let d = kit.callAndWait("host.files.deletePermanently", ["paths": noTrash, "reason": "Deliver is replacing them with new versions."], timeout: 600)
            if let dr = d.result, (dr["failed"] as? [DJ] ?? []).isEmpty, !((dr["declined"] as? NSNumber)?.boolValue ?? false) { return nil }
            return "it was kept (no Trash on that volume)"
        }
        return DLFormat.dl(failed.first?["why"])
    }

    func log(_ text: String, warn: Bool) { kit.log(text, warn: warn) }

    func stop() { lock.lock(); let p = running; lock.unlock(); if let p = p, p.isRunning { p.terminate() } }

    /// Photoshop's action sets and actions (for the format editor). nil + why when Photoshop can't be asked.
    func actions(app: String) -> (sets: [(String, [String])]?, error: String?) {
        let (a, e) = photoshop(DLScripts.actionsScript(), app: app, timeout: 120)
        if let e = e { return (nil, e) }
        guard let j = a.flatMap({ DLScripts.parse($0) }), let sets = j["sets"] as? [DJ] else { return (nil, "Photoshop gave no list of actions") }
        return (sets.map { (DLFormat.dl($0["name"]), ($0["actions"] as? [Any] ?? []).map { DLFormat.dl($0) }) }, nil)
    }
}
