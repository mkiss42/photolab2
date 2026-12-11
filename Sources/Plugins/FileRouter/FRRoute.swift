// FRRoute.swift - File Router plugin (alpha.147, user): File Router inside Turnover. Turnover routes a job
// through one of File Router's zones, named in Turnover's settings ("Elvis Turnover", "Archive"): the File
// Router window opens in Turnover's own program and runs the drop there as usual (checks, Elvis login, dry
// run, decisions); Turnover hears when it has finished. The same file is built into File Router itself,
// where nobody asks it anything.

import AppKit

enum FRRoute {
    /// The zone's id for a zone name, any case and spaces around it ignored.
    static func zoneID(named name: String, in settings: J) -> String? {
        let want = FR.strip(name).lowercased()
        if want.isEmpty { return nil }
        return (settings["zones"] as? [J] ?? []).first { FR.strip(FR.str($0["name"])).lowercased() == want }.map { FR.str($0["id"]) }
    }

    /// The zone names on this Mac (for Turnover's settings).
    static func zoneNames(_ settings: J) -> [String] {
        return (settings["zones"] as? [J] ?? []).map { FR.str($0["name"]) }.filter { !$0.isEmpty }
    }

    /// How a finished drop reads: did everything go (done, nothing failed), and its summary.
    static func outcome(_ job: J) -> (finished: Bool, ok: Bool, text: String) {
        let stage = FR.str(job["stage"])
        guard ["done", "cancelled", "error"].contains(stage) else { return (false, false, "") }
        let sum = job["summary"] as? J ?? [:]
        let failed = (sum["failed"] as? NSNumber)?.intValue ?? 0
        let title = FR.str(sum["title"]), text = FR.str(sum["text"])
        return (true, stage == "done" && failed == 0, [title, text].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private struct Active { let zone: String; var job: String?; let done: (Bool, String) -> Void }
    private static var active: Active?          // main thread

    static var busy: Bool { return active != nil }

    /// Opens File Router and routes `paths` through the zone called `zone`. `done(ok, summary)` on the main thread
    /// when the drop has finished (done, cancelled or stopped). Returns a problem instead when it can't start.
    static func run(zone: String, paths: [String], options: J = [:], done: @escaping (Bool, String) -> Void) -> String? {
        if active != nil { return "File Router is still routing the last one." }
        FRWindow.show()
        guard let w = FRWindow.shared else { return "File Router could not open." }
        w.reload()
        guard let id = zoneID(named: zone, in: w.engine.settings) else {
            let names = zoneNames(w.engine.settings)
            return "File Router on this Mac has no drop zone called \u{201C}\(zone)\u{201D}" +
                (names.isEmpty ? "." : " (it has: \(names.joined(separator: ", "))).") +
                " Set the zone's name in Turnover's Settings, or name the zone that way in File Router. Nothing was copied."
        }
        active = Active(zone: zone, job: nil, done: done)
        let engine = w.engine!
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let first = try engine.start(id, paths, options: options)
                let jid = FR.str(first["job"])
                DispatchQueue.main.async { if !jid.isEmpty, active?.zone == zone { active?.job = jid } }
            } catch {
                let msg = (error as? FRJobError)?.message ?? "\(error)"
                DispatchQueue.main.async { finish(false, msg) }
            }
        }
        return nil
    }

    /// Stops the drop Turnover started (as File Router's own Cancel).
    static func cancel() {
        guard let a = active else { return }
        if let j = a.job, let e = FRWindow.shared?.engine { DispatchQueue.global().async { _ = e.cancel(j) } }
        finish(false, "Cancelled.")
    }

    /// Every snapshot of every drop (any thread).
    static func heard(_ job: J) {
        DispatchQueue.main.async {
            guard let a = active else { return }
            let jid = FR.str(job["job"])
            if let mine = a.job { if jid != mine { return } }
            else if FR.strip(FR.str(job["zone"])).lowercased() != FR.strip(a.zone).lowercased() { return } else { active?.job = jid }
            let o = outcome(job)
            if o.finished { finish(o.ok, o.text) }
        }
    }

    private static func finish(_ ok: Bool, _ text: String) {
        guard let a = active else { return }
        active = nil
        a.done(ok, text)
    }
}
