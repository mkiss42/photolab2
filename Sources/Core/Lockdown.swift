// Lockdown.swift  (PhotoLab alpha.90)
// Settings > Lockdown: tick No Delete, No Copy, No Move or No Rename and PhotoLab refuses that kind of
// file change made by hand on this Mac (menus, keys, drag and drop, the FTP pane, the PhotoLab Desktop,
// plugins' requests). A safety catch for a role, not a security feature: anyone can untick the boxes.
// Example: the ingest Mac at an event - ingest and card handling keep working, but nothing in the
// browser can be moved, renamed or deleted by accident. Ingest itself (its copies, the card erase the
// user opted into) and PhotoLab's own housekeeping are never blocked: only the user's own commands are.

import Foundation

enum LockdownOp: String {
    case delete, copy, move, rename

    static let all: [LockdownOp] = [.delete, .copy, .move, .rename]

    /// "Delete", "Copy" ... as in the Settings boxes ("No Delete").
    var title: String {
        switch self {
        case .delete: return "Delete"
        case .copy: return "Copy"
        case .move: return "Move"
        case .rename: return "Rename"
        }
    }
}

struct LockdownRules: Equatable {
    var blocked: Set<LockdownOp> = []

    init(_ blocked: Set<LockdownOp> = []) { self.blocked = blocked }

    /// From the saved list ("delete", "move" ...); unknown words are ignored.
    init(saved: [String]) { blocked = Set(saved.compactMap { LockdownOp(rawValue: $0) }) }

    /// For saving, in a fixed order.
    var saved: [String] { return LockdownOp.all.filter { blocked.contains($0) }.map { $0.rawValue } }

    var isOn: Bool { return !blocked.isEmpty }

    func blocks(_ op: LockdownOp) -> Bool { return blocked.contains(op) }

    /// A copy or a move: whichever it is.
    func blocks(move: Bool) -> Bool { return blocks(move ? .move : .copy) }

    /// What a drag out of PhotoLab may offer other apps (Finder does the copy or move itself, so the only
    /// way to hold it back is not to offer it). `base` is the usual set; `trash`: also offer the Trash.
    func dragMask(base: [String], trash: Bool) -> [String] {
        var ops = base
        if blocks(.copy) { ops = ops.filter { $0 != "copy" } }
        // .generic lets Finder move on the same volume: it goes with Move.
        if blocks(.move) { ops = ops.filter { $0 != "move" && $0 != "generic" } }
        if trash && !blocks(.delete) { ops.append("delete") }
        return ops
    }

    /// For the log and Help > Short Report: "LOCKDOWN off" or "LOCKDOWN delete,move".
    var reportLine: String { return "LOCKDOWN " + (isOn ? saved.joined(separator: ",") : "off") }

    /// The message when a command is refused (says nothing was changed).
    static func refusal(_ op: LockdownOp) -> (title: String, text: String) {
        return ("\(op.title) is turned off on this Mac",
                "Lockdown is on (PhotoLab Settings > Lockdown): \(op.title.lowercased()) is not allowed here. Nothing was changed.")
    }
}
