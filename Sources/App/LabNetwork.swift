// LabNetwork.swift  (PhotoLab P20, PLAN.md section 7)
// The lab network, the Mac side. Off until a lab code is set (Window > Lab Network). Then:
//  - this PhotoLab answers on port 51844 and says so on Bonjour (_photolab._tcp); it finds the others
//    the same way;
//  - the face database (the main one) is kept the same on every Mac: a change made here tells the
//    others at once ("changes.notify"), they ask for what they have not seen ("changes.since");
//    every 60 s each also asks once, in case a notice was lost (one small request per Mac);
//  - pictures whose metadata PhotoLab rewrote, and folders it changed, on a share: the other Macs
//    showing them re-read just those pictures' details or that folder ("files.changed") instead
//    of finding out by reading the folder again, and keep their thumbnails (same pixels).
// Nothing here reads a file on a share; the only disk work is the face database's own SQLite.
// Logs carry no names of Macs, shares, folders or files.

import AppKit

extension Notification.Name {
    /// The face database changed by records from another Mac (main thread).
    static let photoLabFacesChanged = Notification.Name("PhotoLabFacesChanged")
    /// The list of Macs or their state changed (main thread).
    static let photoLabLabChanged = Notification.Name("PhotoLabLabChanged")
    /// alpha.61: new files landed in these folders ("folders"; "fromLab" when another Mac said so) -
    /// posted by ingest as copies land, at most every 2 s. Panes ignore it (their watchers see local
    /// changes); the Goodbye Drill and the lab network use it.
    static let photoLabNewFiles = Notification.Name("PhotoLabNewFiles")
}

final class LabNetwork: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
    static let shared = LabNetwork()

    private let d = UserDefaults.standard
    private static let codeKey = "lab.code"
    private static let onKey = "lab.on"
    /// alpha.61 (user): on by default with the office's code; a Mac can still turn it off or change
    /// the code (Window > Lab Network). Note: the repository is public, so this code is no secret -
    /// it keeps PhotoLabs of other groups apart, not someone who reads the source.
    static let defaultCode = "stills"

    override init() {
        super.init()
        UserDefaults.standard.register(defaults: [LabNetwork.onKey: true, LabNetwork.codeKey: LabNetwork.defaultCode])
    }
    private let queue = DispatchQueue(label: "photolab.lab", qos: .utility)

    struct Peer {
        var host: String
        var port: Int
        var id: String
        var name: String
        var state = "found"          // found / ok / wrong code / other version / unreachable
        var lastOK: Date?
    }

    /// By Bonjour name (main thread).
    private(set) var peers: [String: Peer] = [:]
    private var server: LabServer?
    private var published: NetService?
    private let browser = NetServiceBrowser()
    private var resolving: [NetService] = []
    private var timer: Timer?
    private var started = false

    // Notices waiting to go out (on `queue`), sent together after a short pause.
    private var pendingFiles: [[String: Any]] = []
    private var pendingFolders: [[String: Any]] = []
    private var pendingFaces = false
    private var flushScheduled = false
    private var pulling = Set<String>()

    var code: String {
        get { return d.string(forKey: LabNetwork.codeKey) ?? "" }
        set { d.set(newValue, forKey: LabNetwork.codeKey) }
    }
    var isOn: Bool {
        get { return d.bool(forKey: LabNetwork.onKey) && !code.isEmpty }
        set { d.set(newValue, forKey: LabNetwork.onKey) }
    }

    var identity: LabIdentity { return LabIdentity(id: Faces.shared.origin, name: ArchiveSharing.computerName, code: code) }
    var port: Int { return server?.port ?? 0 }

    // MARK: On and off

    /// At launch, and whenever the setting changes.
    func apply() {
        if !started {
            started = true
            for name in [Notification.Name.findFoldersChanged, .photoLabNewFiles] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                    guard n.userInfo?["fromLab"] == nil, let f = n.userInfo?["folders"] as? [String] else { return }
                    self?.noteFolders(f)
                }
            }
        }
        if isOn { switchOn() } else { switchOff() }
        post()
    }

    private func switchOn() {
        let me = identity
        if let s = server { s.update(me) } else {
            let s = LabServer(identity: me)
            s.log = { App.log.info($0) }
            s.handler = { [weak self] m, p, id, name in self?.answer(m, p, peerID: id, peerName: name) }
            if !s.start(port: LabWire.defaultPort) && !s.start(port: 0) {
                App.log.warn("E-LAB-3 the lab network could not open a port; it stays off")
                return
            }
            server = s
            ImageMeta.beforeMakingThumbnail = { LabThumbs.shared.waitFor($0) }
        }
        published?.stop()
        let ns = NetService(domain: "local.", type: LabWire.bonjourType, name: me.name, port: Int32(port))
        ns.setTXTRecord(NetService.data(fromTXTRecord: ["id": Data(me.id.utf8), "v": Data(String(LabWire.protocolVersion).utf8)]))
        ns.delegate = self
        ns.publish()
        published = ns
        browser.stop()
        browser.delegate = self
        browser.searchForServices(ofType: LabWire.bonjourType, inDomain: "local.")
        if timer == nil {
            let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.pullAll() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        App.log.info("LAB network on")
    }

    private func switchOff() {
        guard server != nil || published != nil else { return }
        timer?.invalidate()
        timer = nil
        browser.stop()
        published?.stop()
        published = nil
        server?.stop()
        server = nil
        peers = [:]
        App.log.info("LAB network off")
    }

    private func post() { NotificationCenter.default.post(name: .photoLabLabChanged, object: nil) }

    // MARK: Finding the others (Bonjour, main thread)

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        resolving.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        peers[service.name] = nil
        resolving.removeAll { $0 === service }
        post()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        defer { resolving.removeAll { $0 === sender } }
        let txt = sender.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        let id = txt["id"].flatMap { String(data: $0, encoding: .utf8) } ?? ""
        guard !id.isEmpty, id != identity.id, var host = sender.hostName, sender.port > 0 else { return }
        while host.hasSuffix(".") { host.removeLast() }
        var p = Peer(host: host, port: sender.port, id: id, name: sender.name)
        if txt["v"].flatMap({ String(data: $0, encoding: .utf8) }) != String(LabWire.protocolVersion) { p.state = "other version" }
        peers[sender.name] = p
        post()
        if p.state == "found" { pull(sender.name) }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving.removeAll { $0 === sender }
    }

    private func setState(_ key: String, _ state: String) {
        DispatchQueue.main.async {
            guard var p = self.peers[key] else { return }
            let changed = p.state != state
            p.state = state
            if state == "ok" { p.lastOK = Date() }
            self.peers[key] = p
            if changed {
                if state != "ok" { App.log.info("W-LAB-2 a Mac of the lab network: \(state)") }
                self.post()
            }
        }
    }

    /// Macs answering right now, for shared thumbnails (main thread).
    func thumbPeers() -> [(host: String, port: Int)] {
        return peers.values.filter { $0.state == "ok" }.map { (host: $0.host, port: $0.port) }
    }

    private func usable() -> [(String, Peer)] {
        return peers.filter { $0.value.state != "other version" }.map { ($0.key, $0.value) }
    }

    // MARK: Faces

    /// Only the main face database is shared (a road database or a test one stays on its Mac).
    private var sharedDB: FaceDB? {
        return Faces.shared.databaseName == "faces" ? Faces.shared.db : nil
    }

    /// The face database here changed (any thread): tell the others shortly.
    func facesChanged() {
        guard isOn else { return }
        queue.async { self.pendingFaces = true; self.scheduleFlush() }
    }

    private func pullAll() {
        for (k, _) in usable() { pull(k) }
    }

    /// Ask one Mac for the face records not seen here (main thread).
    private func pull(_ key: String) {
        guard isOn, let p = peers[key], sharedDB != nil else { return }
        let me = identity
        // Off the notice queue: a Mac that does not answer holds up nothing else.
        DispatchQueue.global(qos: .utility).async {
            let busy: Bool = self.queue.sync {
                if self.pulling.contains(key) { return true }
                self.pulling.insert(key)
                return false
            }
            if busy { return }
            defer { self.queue.sync { _ = self.pulling.remove(key) } }
            guard let db = self.sharedDB else { return }
            var got = 0, rounds = 0
            while rounds < 40 {
                rounds += 1
                switch LabClient.call(host: p.host, port: p.port, me: me, method: "changes.since", params: ["have": db.heads(), "limit": 500], timeout: 10) {
                case .ok(let r, _, _):
                    self.setState(key, "ok")
                    let recs = r["records"] as? [[String: Any]] ?? []
                    got += db.merge(records: recs)
                    if !(r["more"] as? Bool ?? false) || recs.isEmpty { rounds = 999 }
                case .failed(let why):
                    self.setState(key, why == "code" || why == "proof" ? "wrong code" : why == "protocol" ? "other version" : "unreachable")
                    rounds = 999
                }
            }
            if got > 0 {
                db.mergeSameNames()
                App.log.info("LAB faces: \(got) change(s) from another Mac")
                DispatchQueue.main.async { NotificationCenter.default.post(name: .photoLabFacesChanged, object: nil) }
            }
        }
    }

    // MARK: Files and folders on shares

    /// PhotoLab rewrote a picture's metadata (writer queue): the others keep its thumbnails and
    /// re-read its details.
    func noteRewritten(_ path: String, old: (Int64, Double), new: (Int64, Double)) {
        guard isOn, let sp = LabSharePath.from(path, volumes: VolumeRegistry.shared.volumes) else { return }
        var item = sp.dict
        item["old"] = [Double(old.0), old.1]
        item["new"] = [Double(new.0), new.1]
        queue.async { self.pendingFiles.append(item); self.scheduleFlush() }
    }

    private func noteFolders(_ folders: [String]) {
        guard isOn else { return }
        let vols = VolumeRegistry.shared.volumes
        let items = folders.compactMap { LabSharePath.from($0, volumes: vols)?.dict }
        guard !items.isEmpty else { return }
        queue.async { self.pendingFolders += items; self.scheduleFlush() }
    }

    /// On `queue`: send what gathered in the last half second, one request per Mac.
    private func scheduleFlush() {
        if flushScheduled { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + 0.5) {
            self.flushScheduled = false
            let files = Array(self.pendingFiles.prefix(5000)), folders = Array(self.pendingFolders.prefix(500)), faces = self.pendingFaces
            self.pendingFiles = []
            self.pendingFolders = []
            self.pendingFaces = false
            DispatchQueue.main.async {
                let me = self.identity
                for (key, p) in self.usable() {
                    DispatchQueue.global(qos: .utility).async {
                        if faces, case .failed(let why) = LabClient.call(host: p.host, port: p.port, me: me, method: "changes.notify", timeout: 3) {
                            self.setState(key, why == "code" || why == "proof" ? "wrong code" : "unreachable")
                            return
                        }
                        if !files.isEmpty || !folders.isEmpty {
                            _ = LabClient.call(host: p.host, port: p.port, me: me, method: "files.changed",
                                               params: ["files": files, "folders": folders], timeout: 5)
                        }
                    }
                }
            }
        }
    }

    // Folders another Mac changed, passed on to the panes at most once every 3 s (an ingest there
    // sends a notice every 2 s; each one would re-list the folder here).
    private var labFolders = Set<String>()
    private var labFoldersDue = false
    private var labFoldersLast = Date.distantPast

    private func foldersFromLab(_ folders: [String]) {       // main thread
        labFolders.formUnion(folders)
        if labFoldersDue { return }
        labFoldersDue = true
        let wait = max(0, 3 - Date().timeIntervalSince(labFoldersLast))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            let f = Array(self.labFolders)
            self.labFolders = []
            self.labFoldersDue = false
            self.labFoldersLast = Date()
            for x in f { ListingCache.shared.forget(x) }
            NotificationCenter.default.post(name: .findFoldersChanged, object: nil, userInfo: ["folders": f, "fromLab": true])
        }
    }

    // MARK: Answering (worker thread)

    private func answer(_ method: String, _ params: [String: Any], peerID: String, peerName: String) -> [String: Any]? {
        switch method {
        case "changes.since":
            guard let db = sharedDB else { return ["records": [], "more": false] }
            var have: [String: Int] = [:]
            for (k, v) in params["have"] as? [String: Any] ?? [:] { have[k] = (v as? Int) ?? (v as? NSNumber)?.intValue ?? 0 }
            let limit = min(max(params["limit"] as? Int ?? 500, 1), 2000)
            let r = db.records(after: have, limit: limit)
            return ["records": r.records, "more": r.more]
        case "changes.notify":
            DispatchQueue.main.async {
                if let key = self.peers.first(where: { $0.value.id == peerID })?.key { self.pull(key) }
            }
            return [:]
        case "files.changed":
            let vols = VolumeRegistry.shared.volumes
            var files: [String] = [], folders: [String] = []
            for it in params["files"] as? [[String: Any]] ?? [] {
                guard let sp = LabSharePath(it), let local = sp.local(volumes: vols) else { continue }
                files.append(local)
                // Same pixels, new stamp: the thumbnails made here before stay good.
                if let o = it["old"] as? [Double], let n = it["new"] as? [Double], o.count == 2, n.count == 2 {
                    let old = (Int64(o[0]), o[1]), new = (Int64(n[0]), n[1])
                    App.thumbs?.restamp(path: local, keys: [256, 512, 768, 1024].map { local + "|\($0)" }, from: old, to: new)
                    App.previews?.restamp(path: local, keys: [local], from: old, to: new)
                }
            }
            for it in params["folders"] as? [[String: Any]] ?? [] {
                if let sp = LabSharePath(it), let local = sp.local(volumes: vols) { folders.append(local) }
            }
            if !files.isEmpty || !folders.isEmpty {
                DispatchQueue.main.async {
                    if !files.isEmpty {
                        PhotoFactsStore.shared.forget(files)
                        NotificationCenter.default.post(name: .photoLabFilesWritten, object: nil, userInfo: ["files": files, "fromLab": true])
                    }
                    if !folders.isEmpty { self.foldersFromLab(folders) }
                }
            }
            return ["files": files.count, "folders": folders.count]
        case "thumbs.have", "thumbs.get":
            return LabThumbs.shared.answer(method, params, store: App.thumbs, volumes: VolumeRegistry.shared.volumes)
        default:
            return nil
        }
    }
}

// MARK: - Window > Lab Network

final class LabNetworkWindow: NSWindowController, NSWindowDelegate {
    private static var current: LabNetworkWindow?

    static func show() {
        let w = current ?? LabNetworkWindow()
        current = w
        w.refresh()
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    private let onBox = NSButton(checkboxWithTitle: "Take part in the lab network", target: nil, action: nil)
    private let codeField = NSSecureTextField()
    private let status = NSTextField(labelWithString: "")
    private let list = NSTextField(labelWithString: "")
    private var observer: NSObjectProtocol?

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 320), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Lab Network"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabLabNetwork") { w.center() }
        w.setFrameAutosaveName("PhotoLabLabNetwork")
        observer = NotificationCenter.default.addObserver(forName: .photoLabLabChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let v = window?.contentView else { return }
        let intro = NSTextField(wrappingLabelWithString: "PhotoLabs with the same lab code keep one face database and tell each other which pictures and folders on the shares they changed, so the others refresh just those. Nothing is exchanged without the code; it never crosses the network.")
        let codeLabel = NSTextField(labelWithString: "Lab code:")
        codeField.placeholderString = "the same on every Mac of the lab"
        let save = NSButton(title: "Apply", target: self, action: #selector(applyChanges(_:)))
        onBox.target = self
        onBox.action = #selector(applyChanges(_:))
        list.lineBreakMode = .byWordWrapping
        list.maximumNumberOfLines = 0
        list.textColor = .secondaryLabelColor
        let row = NSStackView(views: [codeLabel, codeField, save])
        row.orientation = .horizontal
        let stack = NSStackView(views: [intro, onBox, row, status, list])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            intro.widthAnchor.constraint(equalTo: stack.widthAnchor),
            list.widthAnchor.constraint(equalTo: stack.widthAnchor),
            codeField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200)])
    }

    @objc private func applyChanges(_ sender: Any?) {
        let lab = LabNetwork.shared
        let typed = codeField.stringValue.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { lab.code = typed }
        if onBox.state == .on && lab.code.isEmpty {
            onBox.state = .off
            status.stringValue = "Type the lab code first."
            return
        }
        lab.isOn = onBox.state == .on
        lab.apply()
        refresh()
    }

    func refresh() {
        let lab = LabNetwork.shared
        onBox.state = lab.isOn ? .on : .off
        codeField.placeholderString = lab.code.isEmpty ? "the same on every Mac of the lab" : "set (type to change)"
        if !lab.isOn {
            status.stringValue = "Off."
            list.stringValue = ""
            return
        }
        status.stringValue = lab.port > 0 ? "On (port \(lab.port)). Faces: \(Faces.shared.databaseName == "faces" ? "shared" : "not shared while another face database is in use")." : "Could not start (see the log)."
        let ps = lab.peers.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        list.stringValue = ps.isEmpty ? "No other PhotoLab found yet." : ps.map { "\($0.name): \($0.state)" }.joined(separator: "\n")
    }
}
