// PluginRooms.swift - alpha.120: plugins on several Macs working on the same file (docs/PROTOCOL.md 1, 2).
// A plugin that opens a file on a share "joins its room": PhotoLab asks the other PhotoLabs of the lab
// network who has the same file open (room.hello - the file is named by its server, share and path, so
// each Mac finds it under its own mount), keeps the list of Macs in the room (members say hello to each
// other every 5 s; a member silent for 15 s, or one that does not answer, has left) and passes the
// plugins' messages between them (room.msg). PhotoLab only relays: what the messages mean is the plugin's
// business (InstaBinder: one Mac writes the binder, the others send it their changes). Files on a local
// disk have no room. Nothing here reads or writes a file. Logs carry no names.

import Foundation

final class PluginRooms {
    static let shared = PluginRooms()

    struct Member {
        var id: String
        var name: String
        var since: Double
        var host: String
        var port: Int
        var seen: Date
        var json: [String: Any] { return ["id": id, "name": name, "since": since] }
    }

    private final class Room {
        let file: String
        let share: LabSharePath
        var since: Double = 0
        weak var proc: PluginProcess?
        var members: [String: Member] = [:]
        init(file: String, share: LabSharePath, proc: PluginProcess) { self.file = file; self.share = share; self.proc = proc }
    }

    private let lock = NSLock()
    private var rooms: [String: Room] = [:]          // by this Mac's path of the file
    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private let queue = DispatchQueue(label: "photolab.rooms", qos: .userInitiated)

    // MARK: What the lab network knows (asked on the main thread, where it lives)

    private func me() -> LabIdentity {
        if Thread.isMainThread { return LabNetwork.shared.identity }
        return DispatchQueue.main.sync { LabNetwork.shared.identity }
    }

    private func peers() -> [(id: String, name: String, host: String, port: Int)] {
        let get = { LabNetwork.shared.commPeers().filter { $0.ok }.map { (id: $0.id, name: $0.name, host: $0.host, port: $0.port) } }
        return Thread.isMainThread ? get() : DispatchQueue.main.sync(execute: get)
    }

    private func labOn() -> Bool {
        return Thread.isMainThread ? LabNetwork.shared.isOn : DispatchQueue.main.sync { LabNetwork.shared.isOn }
    }

    // MARK: Naming a file for the other Macs

    /// How the other Macs find `path`: on a mounted share as server / share / rest; inside a folder this Mac
    /// shares (its own disk or a drive attached to it - alpha.121) under that share's name. nil: nobody else
    /// can reach it.
    static func labPath(_ path: String) -> LabSharePath? {
        if let sp = LabSharePath.from(path, volumes: VolumeRegistry.shared.volumes) { return sp }
        var best: (ServedShare, String)?
        for s in LabNetwork.shared.sharedFolders {
            var root = s.path
            while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
            guard path == root || path.hasPrefix(root + "/") else { continue }
            if best == nil || root.count > best!.1.count { best = (s, root) }     // the innermost shared folder
        }
        guard let b = best else { return nil }
        let s = b.0, root = b.1
        return LabSharePath(host: ArchiveSharing.computerName, share: s.name, rel: path == root ? "" : String(path.dropFirst(root.count + 1)))
    }

    /// This Mac's path for a file another Mac named: a mounted share, else a folder this Mac shares.
    static func localPath(_ sp: LabSharePath) -> String? {
        return sp.local(volumes: VolumeRegistry.shared.volumes) ?? ServedShares.local(sp, in: LabNetwork.shared.sharedFolders)
    }

    // MARK: The plugin's side (called from PluginHost, off the main thread)

    /// {ok, reason?, me {id, name, since}, members [{id, name, since}]} - reason: "off" (lab network off),
    /// "local" (not on a share: nobody else can open it), "file".
    func join(_ file: String, proc: PluginProcess) -> [String: Any] {
        let id = me()
        let who: [String: Any] = ["id": id.id, "name": id.name, "since": 0]
        guard labOn() else { return ["ok": false, "reason": "off", "me": who] }
        guard let sp = PluginRooms.labPath(file) else { return ["ok": false, "reason": "local", "me": who] }
        // who has it open already (their answer: since when)
        let found = ask(peers(), method: "room.hello", params: ["room": sp.dict])
        let now = Date().timeIntervalSince1970
        // joining a room with members: this Mac is the newest, whatever its clock says
        let since = max(now, (found.map { $0.since }.max() ?? 0) + 0.001)
        let room = Room(file: file, share: sp, proc: proc)
        room.since = since
        for m in found { room.members[m.id] = m }
        lock.lock()
        rooms[file] = room
        lock.unlock()
        App.log.info("ROOM-1 joined (\(found.count) other Mac(s) in it)")
        // tell them (they add this Mac and tell their plugins)
        _ = ask(found.map { (id: $0.id, name: $0.name, host: $0.host, port: $0.port) }, method: "room.hello",
                params: ["room": sp.dict, "since": since])
        startTimer()
        return ["ok": true, "me": ["id": id.id, "name": id.name, "since": since], "members": membersJSON(room)]
    }

    func leave(_ file: String) {
        lock.lock()
        let r = rooms.removeValue(forKey: file)
        lock.unlock()
        guard let room = r else { return }
        App.log.info("ROOM-2 left")
        let targets = room.members.values.map { (id: $0.id, name: $0.name, host: $0.host, port: $0.port) }
        let sp = room.share
        queue.async { _ = self.ask(targets, method: "room.bye", params: ["room": sp.dict]) }
    }

    /// A plugin ended: it leaves every room it was in.
    func leaveAll(_ proc: PluginProcess) {
        lock.lock()
        let files = rooms.filter { $0.value.proc == nil || $0.value.proc === proc }.map { $0.key }
        lock.unlock()
        for f in files { leave(f) }
    }

    /// {delivered, failed} - to one member (`to` = its id) or all ("").
    func send(_ file: String, to: String, msg: [String: Any]) -> [String: Any] {
        lock.lock()
        let room = rooms[file]
        let targets = room.map { r in r.members.values.filter { to.isEmpty || $0.id == to }.map { (id: $0.id, name: $0.name, host: $0.host, port: $0.port) } } ?? []
        lock.unlock()
        guard let r = room else { return ["delivered": 0, "failed": 0] }
        let me = self.me()
        let group = DispatchGroup()
        let l = NSLock()
        var ok = 0, gone: [String] = []
        for t in targets {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let res = LabClient.call(host: t.host, port: t.port, me: me, method: "room.msg", params: ["room": r.share.dict, "msg": msg], timeout: 5)
                l.lock()
                if case .ok(let a, _, _) = res, (a["ok"] as? Bool) == true { ok += 1 } else { gone.append(t.id) }
                l.unlock()
                group.leave()
            }
        }
        group.wait()
        if !gone.isEmpty { drop(gone, from: file) }
        return ["delivered": ok, "failed": gone.count]
    }

    // MARK: The other Macs' side (LabNetwork.answer, a worker thread)

    func answer(_ method: String, _ params: [String: Any], peerID: String, peerName: String) -> [String: Any] {
        guard let sp = (params["room"] as? [String: Any]).flatMap(LabSharePath.init),
            let file = PluginRooms.localPath(sp) else { return ["here": NSNull()] }
        lock.lock()
        let room = rooms[file]
        lock.unlock()
        guard let r = room else { return method == "room.msg" ? ["ok": false] : ["here": NSNull()] }
        switch method {
        case "room.hello":
            if let since = (params["since"] as? NSNumber)?.doubleValue, let p = peers().first(where: { $0.id == peerID }) {
                lock.lock()
                let isNew = r.members[peerID] == nil || r.members[peerID]?.since != since
                r.members[peerID] = Member(id: peerID, name: peerName, since: since, host: p.host, port: p.port, seen: Date())
                lock.unlock()
                if isNew { tellMembers(r) }
            }
            return ["here": r.since]
        case "room.bye":
            drop([peerID], from: file)
            return ["ok": true]
        case "room.msg":
            lock.lock()
            if r.members[peerID] != nil { r.members[peerID]?.seen = Date() }
            let known = r.members[peerID] != nil
            lock.unlock()
            guard known, let msg = params["msg"] as? [String: Any] else { return ["ok": false] }
            r.proc?.notice("room.msg", ["file": file, "from": ["id": peerID, "name": peerName], "msg": msg])
            return ["ok": true]
        default:
            return ["ok": false]
        }
    }

    // MARK: Keeping the list right

    /// Asks each Mac in parallel; the ones that have the room open come back as members.
    private func ask(_ targets: [(id: String, name: String, host: String, port: Int)], method: String, params: [String: Any]) -> [Member] {
        if targets.isEmpty { return [] }
        let me = self.me()
        let group = DispatchGroup()
        let l = NSLock()
        var out: [Member] = []
        for t in targets {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let r = LabClient.call(host: t.host, port: t.port, me: me, method: method, params: params, timeout: 3)
                if case .ok(let a, let pid, let pname) = r, let since = (a["here"] as? NSNumber)?.doubleValue {
                    l.lock()
                    out.append(Member(id: pid, name: pname, since: since, host: t.host, port: t.port, seen: Date()))
                    l.unlock()
                }
                group.leave()
            }
        }
        group.wait()
        return out
    }

    private func drop(_ ids: [String], from file: String) {
        lock.lock()
        guard let r = rooms[file] else { lock.unlock(); return }
        var changed = false
        for i in ids where r.members.removeValue(forKey: i) != nil { changed = true }
        lock.unlock()
        if changed { tellMembers(r) }
    }

    private func membersJSON(_ r: Room) -> [[String: Any]] {
        let id = me()
        lock.lock()
        defer { lock.unlock() }
        return [["id": id.id, "name": id.name, "since": r.since]] + r.members.values.map { $0.json }
    }

    private func tellMembers(_ r: Room) {
        r.proc?.notice("room.members", ["file": r.file, "members": membersJSON(r)])
    }

    private func startTimer() {
        lock.lock()
        defer { lock.unlock() }
        if timer != nil { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    /// Every 5 s: hello to each member (one that does not answer has left); members not heard for 15 s have
    /// left; every 30 s also ask the other Macs (one that joined while the network was split comes back).
    private func tick() {
        ticks += 1
        lock.lock()
        let all = Array(rooms.values)
        lock.unlock()
        if all.isEmpty {
            lock.lock(); timer?.cancel(); timer = nil; lock.unlock()
            return
        }
        let everyone = ticks % 6 == 0 ? peers() : []
        for r in all {
            lock.lock()
            let members = Array(r.members.values)
            let since = r.since
            lock.unlock()
            let answered = ask(members.map { (id: $0.id, name: $0.name, host: $0.host, port: $0.port) }, method: "room.hello",
                               params: ["room": r.share.dict, "since": since])
            let ok = Set(answered.map { $0.id })
            let stale = members.filter { !ok.contains($0.id) && Date().timeIntervalSince($0.seen) > 15 }.map { $0.id }
            lock.lock()
            for a in answered { r.members[a.id]?.seen = Date(); r.members[a.id]?.since = a.since }
            lock.unlock()
            if !stale.isEmpty { App.log.info("ROOM-3 \(stale.count) Mac(s) left without saying so"); drop(stale, from: r.file) }
            if !everyone.isEmpty {
                let others = everyone.filter { p in !members.contains { $0.id == p.id } }
                let more = ask(others, method: "room.hello", params: ["room": r.share.dict, "since": since])
                if !more.isEmpty {
                    lock.lock()
                    for m in more { r.members[m.id] = m }
                    lock.unlock()
                    tellMembers(r)
                }
            }
        }
    }
}
