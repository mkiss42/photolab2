// LabShared.swift - alpha.165 (user): small lists kept the same on every PhotoLab of the lab network, first
// InstaBinder's caption presets. Each list is records by id; a change is a whole record with the time it was
// made (ms) and the Mac that made it; the newest wins (time, then Mac id - every Mac decides the same way);
// a deletion stays as a record (tombstone) so it travels too. No files: the lists live in PhotoLab's settings
// (so Export PhotoLab Data carries them). Pure Foundation: the merge is checked by --phototest (T-PHOTO-123).
// Peer methods `shared.get` / `shared.notify` (docs/PROTOCOL.md section 1); plugin requests
// `host.lab.shared.get` / `host.lab.shared.put` and the notice `lab.shared.changed` (section 2).

import Foundation

enum LabShared {
    /// The lists that exist. Anything else asked for by a peer or a plugin is refused (nothing else is kept).
    static let collections: Set<String> = ["instabinder.captions"]
    static let maxRecords = 2000
    static let maxJSON = 256 * 1024

    struct Record: Equatable {
        var id: String
        /// When it was changed, ms since 1970.
        var at: Double
        /// The Mac that changed it (its lab id).
        var by: String
        var deleted: Bool
        /// The record's content (JSON text; "" when deleted).
        var json: String

        init(id: String, at: Double, by: String, deleted: Bool, json: String) {
            self.id = id; self.at = at; self.by = by; self.deleted = deleted; self.json = deleted ? "" : json
        }

        init?(_ d: [String: Any]) {
            guard let id = d["id"] as? String, !id.isEmpty, id.count <= 100,
                  let at = (d["at"] as? NSNumber)?.doubleValue ?? (d["at"] as? Double), at.isFinite, at > 0 else { return nil }
            let deleted = (d["deleted"] as? Bool) ?? ((d["deleted"] as? NSNumber)?.boolValue ?? false)
            let json = d["json"] as? String ?? ""
            if !deleted && (json.isEmpty || json.utf8.count > LabShared.maxJSON) { return nil }
            self.init(id: id, at: at, by: (d["by"] as? String) ?? "", deleted: deleted, json: json)
        }

        var dict: [String: Any] {
            return ["id": id, "at": at, "by": by, "deleted": deleted, "json": json]
        }

        /// The content as JSON (nil when deleted or unreadable).
        var object: [String: Any]? {
            guard !deleted, let d = json.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any]
        }
    }

    /// `a` replaces `b` (the same id): later time, or the same time and the larger Mac id.
    static func wins(_ a: Record, over b: Record) -> Bool {
        if a.at != b.at { return a.at > b.at }
        if a.by != b.by { return a.by > b.by }
        return a.deleted && !b.deleted
    }

    /// The local list with incoming records merged in; `changed` when anything here is different now.
    static func merge(_ local: [Record], _ incoming: [Record]) -> (merged: [Record], changed: Bool) {
        var byID: [String: Record] = [:]
        var order: [String] = []
        for r in local where byID[r.id] == nil { byID[r.id] = r; order.append(r.id) }
        var changed = false
        for r in incoming {
            if let have = byID[r.id] {
                if wins(r, over: have) && r != have { byID[r.id] = r; changed = true }
            } else {
                if order.count >= maxRecords { continue }
                byID[r.id] = r
                order.append(r.id)
                changed = true
            }
        }
        return (order.compactMap { byID[$0] }, changed)
    }

    /// A change made here: the record stamped later than any it replaces (a Mac whose clock is behind still wins
    /// over what it has seen).
    static func stamp(_ id: String, json: String?, by: String, now: Double, existing: Record?) -> Record {
        let at = max(now, (existing?.at ?? 0) + 1)
        return Record(id: id, at: at, by: by, deleted: json == nil, json: json ?? "")
    }

    static func decode(_ raw: Any?) -> [Record] {
        return (raw as? [[String: Any]] ?? []).compactMap { Record($0) }
    }

    static func encode(_ list: [Record]) -> [[String: Any]] { return list.map { $0.dict } }
}
