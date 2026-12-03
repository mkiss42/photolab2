// Comm.swift  (PhotoLab, alpha.84: Comm - paths passed between the PhotoLabs of the lab network)
// The plain logic of Comm: what a message is on the wire and in the history, the bracket rule for
// messages that must be acknowledged, and how the history is kept short. Pure Foundation (tested in
// --phototest, T-PHOTO-98). Nothing here touches a file.
//
// A message goes from one PhotoLab to one other or to all ("comm.send", docs/PROTOCOL.md 1). Its paths
// travel as the sender's path plus, for a path on a share, the server / share / rest (LabSharePath),
// so each Mac finds the same item under its own mount. A path on the sender's own disk can't be found
// elsewhere; it is shown, not opened.

import Foundation

/// One path in a message.
struct CommItem: Equatable {
    var path: String              // as the sending Mac sees it
    var isDir: Bool
    var share: LabSharePath?      // nil: on the sender's own disk

    init(path: String, isDir: Bool, share: LabSharePath?) {
        self.path = path
        self.isDir = isDir
        self.share = share
    }

    init?(_ d: [String: Any]) {
        guard let p = d["path"] as? String, p.hasPrefix("/"), p.count <= 4096 else { return nil }
        path = p
        isDir = d["dir"] as? Bool ?? false
        share = (d["share"] as? [String: Any]).flatMap { LabSharePath($0) }
    }

    var dict: [String: Any] {
        var d: [String: Any] = ["path": path, "dir": isDir]
        if let s = share { d["share"] = s.dict }
        return d
    }

    var name: String { return Paths.lastComponent(path) }

    /// Where this item is on this Mac (nil: not on a share this Mac has mounted).
    func local(volumes: [VolumeRecord]) -> String? {
        return share?.local(volumes: volumes)
    }
}

struct CommMessage {
    var id: String
    var time: Double              // seconds since 1970 (the sender's clock)
    var fromID: String
    var fromName: String
    var toID: String              // "" = All
    var toName: String
    var text: String
    var items: [CommItem]
    var outgoing = false
    /// Outgoing: "sending" while it goes out, then "sent".
    var state = "sent"
    /// Outgoing: the Macs it did not reach.
    var failed: [String] = []
    /// Outgoing: how many Macs it reached.
    var delivered = 0

    static let maxText = 4000
    static let maxItems = 200

    var toAll: Bool { return toID.isEmpty }

    /// The text of the message box it raises on the receiving Macs (CommText.alert), if any.
    var alert: String? { return CommText.alert(in: text) }

    init(id: String, time: Double, fromID: String, fromName: String, toID: String, toName: String,
         text: String, items: [CommItem]) {
        self.id = id
        self.time = time
        self.fromID = fromID
        self.fromName = fromName
        self.toID = toID
        self.toName = toName
        self.text = String(text.prefix(CommMessage.maxText))
        self.items = Array(items.prefix(CommMessage.maxItems))
    }

    /// What travels (never the sender's own delivery state).
    var wire: [String: Any] {
        return ["id": id, "time": time, "from": fromID, "fromName": fromName, "to": toID, "toName": toName,
                "text": text, "items": items.map { $0.dict }]
    }

    /// What the history keeps.
    var stored: [String: Any] {
        var d = wire
        d["out"] = outgoing
        d["state"] = state
        d["failed"] = failed
        d["delivered"] = delivered
        return d
    }

    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String, !id.isEmpty, id.count <= 64 else { return nil }
        let t = (d["time"] as? Double) ?? (d["time"] as? NSNumber)?.doubleValue ?? 0
        let items = (d["items"] as? [[String: Any]] ?? []).compactMap { CommItem($0) }
        let text = d["text"] as? String ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && items.isEmpty { return nil }
        self.init(id: id, time: t, fromID: d["from"] as? String ?? "", fromName: d["fromName"] as? String ?? "",
                  toID: d["to"] as? String ?? "", toName: d["toName"] as? String ?? "", text: text, items: items)
        outgoing = d["out"] as? Bool ?? false
        state = d["state"] as? String ?? "sent"
        if state == "sending" { state = "sent" }      // the app quit while it went out
        failed = d["failed"] as? [String] ?? []
        delivered = d["delivered"] as? Int ?? 0
    }
}

enum CommText {
    /// The bracket rule (not in the user guide): a message that starts with "[" and has a closing "]"
    /// raises a message box on the receiving Macs that must be acknowledged; the box shows what is
    /// between the brackets. Only at the start, so a "[" further on in ordinary text (a file name
    /// typed by hand) never stops anyone's work.
    static func alert(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("["), let close = t.firstIndex(of: "]") else { return nil }
        let inner = t[t.index(after: t.startIndex)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : String(inner.prefix(1000))
    }

    /// alpha.95 (user): how a message reads in the history and the toast - a message-box message without
    /// its square brackets ("[Lunch in 5] see you" reads "Lunch in 5 see you"). What travels keeps them.
    static func shown(_ text: String) -> String {
        guard alert(in: text) != nil else { return text }
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        t.removeFirst()                                   // the "["
        if let close = t.firstIndex(of: "]") { t.remove(at: close) }
        return t.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// alpha.95 (user): "/clear" sent from Comm clears the history on every PhotoLab ("comm.clear").
    static func isClear(_ text: String) -> Bool {
        return text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/clear"
    }
}

enum CommHistory {
    /// The history keeps this many messages (the oldest go first).
    static let limit = 300

    /// `list` with `m` at the end (once: a message already there by id is not added again), at most `limit` long.
    static func adding(_ m: CommMessage, to list: [CommMessage], limit: Int = CommHistory.limit) -> [CommMessage] {
        if list.contains(where: { $0.id == m.id && $0.outgoing == m.outgoing }) { return list }
        var out = list
        out.append(m)
        if out.count > limit { out.removeFirst(out.count - limit) }
        return out
    }
}
