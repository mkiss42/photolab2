// DLRunner.swift - Deliver plugin (alpha.60): runs one drop, picture by picture.
// The outputs are written by Photoshop (or Adobe DNG Converter), told exactly which new file to make,
// as InDesign writes BinderDrop's pages: Deliver itself changes no file. A file it replaces goes to the
// Trash through PhotoLab first. Foundation only; DLEnv is PhotoLab + Photoshop on a Mac, stand-ins in
// the self-test.

import Foundation

protocol DLEnv: AnyObject {
    func exists(_ path: String) -> Bool
    /// Runs a script in Photoshop; returns what it answered (JSON text) or an error.
    func photoshop(_ script: String, app: String, timeout: Int) -> (answer: String?, error: String?)
    /// The DNG converter's program, or nil when it isn't installed.
    func dngConverter() -> String?
    func runDNG(_ exe: String, _ args: [String], timeout: Int) -> (status: Int32, error: String)
    func makeFolders(_ paths: [String]) -> String?
    /// Old outputs being replaced: to the Trash (through PhotoLab). nil = done.
    func trash(_ paths: [String]) -> String?
    func log(_ text: String, warn: Bool)
}

struct DLResult {
    var made: [String] = []
    var failed: [(name: String, why: String)] = []
    var skipped: [(name: String, why: String)] = []
    var stopped = false

    var summary: String {
        var s = made.count == 1 ? "1 file delivered" : "\(made.count) files delivered"
        if !failed.isEmpty { s += ", \(failed.count) failed" }
        if !skipped.isEmpty { s += ", \(skipped.count) skipped" }
        if stopped { s += " (stopped)" }
        return s + "."
    }
}

/// What became of one picture (the queue list shows it).
enum DLItemState: Equatable {
    case waiting, working, done, failed(String), skipped(String), stopped
}

final class DLRunner {
    let env: DLEnv
    let format: DLFormat
    let photoshopApp: String
    var cancelled: () -> Bool = { false }
    var progress: (Int, Int, String) -> Void = { _, _, _ in }
    /// alpha.64: each picture's state as it changes (by its source path).
    var itemState: (String, DLItemState) -> Void = { _, _ in }
    private static let stoppedMark = "\u{0}stopped"
    static var photoshopTimeout = 900
    static var dngTimeout = 600

    init(env: DLEnv, format: DLFormat, photoshopApp: String) {
        self.env = env; self.format = format; self.photoshopApp = photoshopApp
    }

    /// `replace`: the clashing outputs were chosen to be replaced (they go to the Trash first).
    func run(_ plan: DLPlan, outDir: String, replace: Bool) -> DLResult {
        var r = DLResult()
        r.skipped = plan.skipped
        for s in plan.skippedSources { itemState(s.0, .skipped(s.1)) }
        let total = plan.items.count
        env.log("I-DELIVER-1 start: format \(DLUtil.ascii(format.name)), \(total) picture(s), \(plan.skipped.count) skipped", warn: false)
        if total == 0 { return r }
        if let e = env.makeFolders([outDir]) {
            for it in plan.items { r.failed.append((DLRunner.name(it.source), "the output folder could not be made: \(e)")); itemState(it.source, .failed("the output folder could not be made")) }
            env.log("E-DELIVER-1 output folder could not be made", warn: true)
            return r
        }
        var dng: String? = nil
        if format.kind == .dng {
            dng = env.dngConverter()
            if dng == nil {
                for it in plan.items {
                    r.failed.append((DLRunner.name(it.source), "Adobe DNG Converter is not installed in Applications"))
                    itemState(it.source, .failed("Adobe DNG Converter is not installed"))
                }
                env.log("E-DELIVER-2 Adobe DNG Converter not found", warn: true)
                return r
            }
        }
        // Replace: the earlier outputs go to the Trash in one request (one question where there is no Trash).
        var notReplaced = Set<String>()
        let olds = plan.items.filter { $0.clash }.map { $0.target }
        if replace && !olds.isEmpty {
            if env.trash(olds) != nil {
                for p in olds where env.exists(p) { notReplaced.insert(p) }
                env.log("E-DELIVER-3 \(notReplaced.count) old output(s) not removed, kept", warn: true)
            }
        }
        for (i, it) in plan.items.enumerated() {
            if cancelled() {
                r.stopped = true
                for rest in plan.items[i...] { r.skipped.append((DLRunner.name(rest.source), "stopped before it was delivered")); itemState(rest.source, .stopped) }
                env.log("W-DELIVER-1 stopped by the user after \(i) of \(total)", warn: true)
                break
            }
            progress(i, total, DLRunner.name(it.source))
            let n = i + 1
            if it.clash {
                if !replace { r.skipped.append((DLRunner.name(it.source), "already in the output folder")); itemState(it.source, .skipped("already in the output folder")); continue }
                if notReplaced.contains(it.target) {
                    r.failed.append((DLRunner.name(it.source), "the earlier file could not be moved to the Trash, so it was kept and nothing new was saved"))
                    itemState(it.source, .failed("the earlier file was kept"))
                    continue
                }
            }
            if env.exists(it.target) {
                r.failed.append((DLRunner.name(it.source), "a file of that name is in the output folder; nothing was saved over it"))
                itemState(it.source, .failed("a file of that name is in the output folder"))
                env.log("E-DELIVER-4 file \(n): output name taken, not written", warn: true)
                continue
            }
            itemState(it.source, .working)
            let e = format.kind == .dng ? convertDNG(it, exe: dng!) : viaPhotoshop(it)
            if e == DLRunner.stoppedMark {
                r.stopped = true
                r.skipped.append((DLRunner.name(it.source), "stopped while it was being made; nothing was saved"))
                itemState(it.source, .stopped)
                for rest in plan.items[(i + 1)...] { r.skipped.append((DLRunner.name(rest.source), "stopped before it was delivered")); itemState(rest.source, .stopped) }
                env.log("W-DELIVER-1 stopped by the user during file \(n) of \(total)", warn: true)
                break
            } else if let e = e {
                r.failed.append((DLRunner.name(it.source), e))
                itemState(it.source, .failed(e))
                env.log("E-DELIVER-5 file \(n): not delivered (\(format.kind == .dng ? "DNG Converter" : "Photoshop") reported a problem)", warn: true)
            } else {
                r.made.append(it.target)
                itemState(it.source, .done)
            }
        }
        progress(total, total, "")
        env.log("I-DELIVER-2 done: \(r.made.count) made, \(r.failed.count) failed, \(r.skipped.count) skipped", warn: false)
        return r
    }

    static func name(_ p: String) -> String { return (p as NSString).lastPathComponent }

    /// Open, adjust, save: three Photoshop steps. Stop between them (or a step cut short) closes the
    /// document without saving. nil = made; stoppedMark = stopped; otherwise why not.
    func viaPhotoshop(_ it: DLPlan.Item) -> String? {
        let job = DLScripts.job(format, source: it.source, target: it.target)
        var docID: Int? = nil
        func closeDoc() {
            if let id = docID { _ = env.photoshop(DLScripts.closeScript(id: id), app: photoshopApp, timeout: 300) }
        }
        for step in [DLScripts.Step.open, .adjust, .save] {
            if cancelled() { closeDoc(); return DLRunner.stoppedMark }
            let (answer, err) = env.photoshop(DLScripts.stepScript(step, job, id: docID), app: photoshopApp, timeout: DLRunner.photoshopTimeout)
            if cancelled() {
                // Stopped during this step: Photoshop finishes the step it is in, then the picture is closed unsaved.
                if step == .open, let a = answer, let j = DLScripts.parse(a), let id = (j["id"] as? NSNumber)?.intValue { docID = id }
                if step != .save { closeDoc() }
                return step == .save && env.exists(it.target) ? nil : DLRunner.stoppedMark
            }
            if let e = err { closeDoc(); return e }
            guard let a = answer, let j = DLScripts.parse(a) else { closeDoc(); return "Photoshop gave no answer that Deliver understands" }
            if step == .open, let id = (j["id"] as? NSNumber)?.intValue { docID = id }
            if (j["ok"] as? NSNumber)?.boolValue != true {
                if step != .save { closeDoc() }
                return "Photoshop: " + DLFormat.dl(j["error"])
            }
            if step == .open && docID == nil { return "Photoshop opened the picture but did not say which document it is" }
        }
        if !env.exists(it.target) { return "Photoshop said it saved the file, but it isn\u{2019}t in the output folder" }
        return nil
    }

    func convertDNG(_ it: DLPlan.Item, exe: String) -> String? {
        let dir = (it.target as NSString).deletingLastPathComponent, name = (it.target as NSString).lastPathComponent
        let (status, err) = env.runDNG(exe, DLScripts.dngArgs(format, source: it.source, outDir: dir, name: name), timeout: DLRunner.dngTimeout)
        if cancelled() {
            // Stopped mid-conversion: a half-written DNG goes to the Trash (through PhotoLab).
            if status != 0 && env.exists(it.target) { _ = env.trash([it.target]) }
            return status == 0 && env.exists(it.target) ? nil : DLRunner.stoppedMark
        }
        if !env.exists(it.target) {
            return "Adobe DNG Converter made no DNG" + (status != 0 ? " (it stopped with code \(status))" : "") + (err.isEmpty ? "" : ": " + err)
        }
        return nil
    }
}

enum DLUtil {
    /// ASCII only (the logs): anything else becomes "?".
    static func ascii(_ s: String) -> String {
        return String(String.UnicodeScalarView(s.unicodeScalars.map { $0.value < 128 && $0.value >= 32 ? $0 : "?" }))
    }
}
