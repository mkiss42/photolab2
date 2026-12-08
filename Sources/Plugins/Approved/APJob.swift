// APJob.swift - Approved plugin: the progress / stop handle of a long operation (the app's txn.Job): overall
// message and fraction, files and bytes, the file in progress with its phase, speed, time left and the
// diagnostics lines the progress window shows on request.

import Foundation

final class APJob {
    private let lock = NSLock()
    private var _message = ""
    private var _frac = 0.0
    var message: String { lock.lock(); defer { lock.unlock() }; return _message }
    var frac: Double { lock.lock(); defer { lock.unlock() }; return _frac }
    private var stop = false
    private(set) var log: [(Double, String)] = []
    private let t0 = Date()
    private var filesTotal = 0, filesDone = 0
    private var bytesTotal: Int64 = 0, bytesDone: Int64 = 0, base: Int64 = 0
    private var cur: J? = nil
    private var samples: [(Double, Int64)] = []

    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stop }
    func cancel() { lock.lock(); stop = true; lock.unlock() }

    func msg(_ m: String, _ f: Double? = nil) {
        lock.lock(); _message = m; if let f = f { _frac = max(0, min(1, f)) }; lock.unlock()
    }

    func diag(_ text: String) {
        lock.lock()
        if log.count < 20000 { log.append((Double(Int(Date().timeIntervalSince(t0) * 10)) / 10, text)) }
        lock.unlock()
    }

    func plan(files: Int, bytes: Int64) {
        lock.lock()
        filesTotal = files; bytesTotal = bytes; filesDone = 0; bytesDone = 0; base = 0; cur = nil; samples = []
        lock.unlock()
        diag("Planned: \(files) file(s), \(AP.humanBytes(bytes))")
    }

    func beginFile(_ name: String, _ size: Int64) {
        lock.lock(); cur = ["name": name, "phase": "", "done": 0, "total": NSNumber(value: size)]; lock.unlock()
        diag("Start \(name) (\(AP.humanBytes(size)))")
    }

    func progress(_ done: Int64, _ total: Int64, _ phase: String? = nil) {
        lock.lock()
        var c = cur ?? ["name": "", "phase": "", "done": 0, "total": 0]
        var newPhase: String? = nil
        if let p = phase, p != AP.str(c["phase"]) { c["phase"] = p; newPhase = p }
        c["done"] = NSNumber(value: done)
        if total > 0 { c["total"] = NSNumber(value: total) }
        cur = c
        if let p = phase, p.lowercased().hasPrefix("copy") || p.lowercased().hasPrefix("download") || p.lowercased().hasPrefix("mov") {
            bytesDone = base + done
            let t = Date().timeIntervalSince1970
            samples.append((t, bytesDone))
            samples = samples.filter { t - $0.0 <= 6 }
        }
        let name = AP.str(c["name"])
        lock.unlock()
        if let p = newPhase { diag("  \(p) \(name)") }
    }

    func endFile(ok: Bool = true, note: String = "") {
        lock.lock()
        let c = cur
        if let c = c { base += AP.i64(c["total"]) ?? 0; bytesDone = base }
        filesDone += 1
        cur = nil
        lock.unlock()
        if let c = c { diag("  \(ok ? "Done" : "FAILED") \(AP.str(c["name"]))\(note.isEmpty ? "" : ": " + note)") }
    }

    func detail() -> Any {
        lock.lock(); defer { lock.unlock() }
        if filesTotal == 0 && cur == nil { return NSNull() }
        let el = Date().timeIntervalSince(t0)
        var speed = 0.0
        if samples.count >= 2, let a = samples.first, let b = samples.last, b.0 > a.0 { speed = Double(b.1 - a.1) / (b.0 - a.0) }
        let eta: Any = speed > 1 && bytesTotal > bytesDone ? Double(bytesTotal - bytesDone) / speed : NSNull()
        return ["files_done": filesDone, "files_total": filesTotal, "bytes_done": NSNumber(value: bytesDone),
                "bytes_total": NSNumber(value: bytesTotal), "speed": speed, "eta": eta, "elapsed": el, "cur": cur ?? NSNull()] as J
    }

    func logFrom(_ i: Int) -> ([[Any]], Int) {
        lock.lock(); defer { lock.unlock() }
        let from = max(0, min(i, log.count))
        return (log[from...].map { [$0.0, $0.1] }, log.count)
    }
}

/// A running operation the page polls (job_poll).
final class APRun {
    let id = AP.newID("J")
    let kind: String
    let job = APJob()
    private let l = NSLock()
    private var _done = false, _result: Any = NSNull(), _error: String? = nil
    var done: Bool { get { l.lock(); defer { l.unlock() }; return _done } set { l.lock(); _done = newValue; l.unlock() } }
    var result: Any { get { l.lock(); defer { l.unlock() }; return _result } set { l.lock(); _result = newValue; l.unlock() } }
    var error: String? { get { l.lock(); defer { l.unlock() }; return _error } set { l.lock(); _error = newValue; l.unlock() } }
    init(_ kind: String) { self.kind = kind }
}
