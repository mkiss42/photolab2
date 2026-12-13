// LabSharedStore.swift - alpha.165 (user): the lab's shared lists on this Mac (Core/LabShared.swift): kept in
// PhotoLab's settings (so Export PhotoLab Data carries them), changed by plugins (host.lab.shared.put), and kept
// the same on every PhotoLab of the lab network: a change here tells the others at once (shared.notify), they ask
// for the list (shared.get) and merge it; every minute each Mac also asks the others once, in case a notice was
// lost. Running plugins hear of changes from other Macs (lab.shared.changed). No files are written.

import AppKit

extension Notification.Name {
    /// A shared list changed (userInfo "collection"); main thread.
    static let photoLabSharedChanged = Notification.Name("PhotoLabSharedChanged")
}

final class LabSharedStore {
    static let shared = LabSharedStore()
    private let lock = NSLock()

    static func key(_ c: String) -> String { return "labShared." + c }

    /// The records of a list, deletions included (any thread).
    func records(_ c: String) -> [LabShared.Record] {
        guard LabShared.collections.contains(c) else { return [] }
        lock.lock(); defer { lock.unlock() }
        return LabShared.decode(UserDefaults.standard.array(forKey: LabSharedStore.key(c)))
    }

    private func save(_ c: String, _ list: [LabShared.Record]) {
        UserDefaults.standard.set(LabShared.encode(list), forKey: LabSharedStore.key(c))
    }

    /// A change made on this Mac (a plugin, or an import): `json` nil = deleted. Tells the other Macs.
    @discardableResult
    func put(_ c: String, id: String, json: String?) -> LabShared.Record? {
        guard LabShared.collections.contains(c), !id.isEmpty, id.count <= 100 else { return nil }
        if let j = json, j.isEmpty || j.utf8.count > LabShared.maxJSON { return nil }
        lock.lock()
        var list = LabShared.decode(UserDefaults.standard.array(forKey: LabSharedStore.key(c)))
        let have = list.first { $0.id == id }
        let r = LabShared.stamp(id, json: json, by: Faces.shared.origin, now: (Date().timeIntervalSince1970 * 1000).rounded(), existing: have)
        if let i = list.firstIndex(where: { $0.id == id }) { list[i] = r } else {
            if list.count >= LabShared.maxRecords { lock.unlock(); return nil }
            list.append(r)
        }
        save(c, list)
        lock.unlock()
        LabNetwork.shared.sharedChanged(c)
        return r
    }

    /// Records from another Mac (or an import). Returns true when this Mac's list changed; then the running
    /// plugins are told.
    @discardableResult
    func merge(_ c: String, _ incoming: [LabShared.Record]) -> Bool {
        guard LabShared.collections.contains(c), !incoming.isEmpty else { return false }
        lock.lock()
        let local = LabShared.decode(UserDefaults.standard.array(forKey: LabSharedStore.key(c)))
        let m = LabShared.merge(local, incoming)
        if m.changed { save(c, m.merged) }
        lock.unlock()
        if m.changed {
            App.log.info("LAB shared list \(c): changes merged")
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .photoLabSharedChanged, object: nil, userInfo: ["collection": c])
                PluginStore.shared.noticeAll("lab.shared.changed", ["collection": c])
            }
        }
        return m.changed
    }
}
