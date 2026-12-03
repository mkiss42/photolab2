// CommCenter.swift  (PhotoLab, alpha.84: Comm)
// Comm passes paths (with a line of text) between the PhotoLabs of the lab network: to one Mac or to
// All. This file is the part that runs whether the Comm window is open or not:
//  - sending ("comm.send" to each Mac, off the main thread, one short request per Mac) and receiving
//    (LabNetwork answers "comm.send" through CommCenter.received);
//  - the history (UserDefaults "comm.history", the last 300 messages; kept between launches, left out
//    of Export PhotoLab Data);
//  - the toast at the top right when a message comes in and the Comm window is not open;
//  - the message box a message starting with "[...]" raises on the receiving Macs (CommAlert; not in
//    the user guide): over every app, on every screen, until OK.
// Nothing here reads or changes a file. Logs carry no names of Macs or paths.

import AppKit

extension Notification.Name {
    /// The Comm history changed (main thread).
    static let photoLabCommChanged = Notification.Name("PhotoLabCommChanged")
}

/// A Mac Comm can send to.
struct CommMac {
    var id: String
    var name: String
    var host: String
    var port: Int
    var ok: Bool
}

final class CommCenter {
    static let shared = CommCenter()
    private static let historyKey = "comm.history"

    /// Oldest first (main thread).
    private(set) var history: [CommMessage] = []
    /// Messages that came in while the Comm window was not in front (main thread).
    private(set) var unread = 0

    private init() {
        let raw = UserDefaults.standard.array(forKey: CommCenter.historyKey) as? [[String: Any]] ?? []
        history = Array(raw.compactMap { CommMessage($0) }.suffix(CommHistory.limit))
    }

    private func save() {
        UserDefaults.standard.set(history.map { $0.stored }, forKey: CommCenter.historyKey)
    }

    private func changed() {
        save()
        NotificationCenter.default.post(name: .photoLabCommChanged, object: nil)
    }

    func clearHistory() {
        history = []
        unread = 0
        changed()
    }

    /// alpha.93 (user): "/clear" sent from Comm - the history is cleared here and on every PhotoLab answering
    /// ("comm.clear"; an older PhotoLab answers "unknown method" and keeps its history).
    func clearEverywhere() {
        clearHistory()
        CommToast.shared.hide()
        let targets = macs().filter { $0.ok }
        let me = LabNetwork.shared.identity
        App.log.info("COMM history cleared here and sent to \(targets.count) Mac(s)")
        for target in targets {
            DispatchQueue.global(qos: .userInitiated).async {
                let r = LabClient.call(host: target.host, port: target.port, me: me, method: "comm.clear", params: [:], timeout: 5)
                if case .ok = r { return }
                App.log.info("W-COMM-2 a Mac did not clear its Comm history")
            }
        }
    }

    /// "comm.clear" from another PhotoLab that proved the lab code (worker thread).
    static func clearReceived() -> [String: Any] {
        DispatchQueue.main.async {
            App.log.info("COMM history cleared by another PhotoLab")
            CommToast.shared.hide()
            CommCenter.shared.clearHistory()
        }
        return ["ok": true]
    }

    func markRead() {
        if unread == 0 { return }
        unread = 0
        NotificationCenter.default.post(name: .photoLabCommChanged, object: nil)
    }

    /// The other PhotoLabs (main thread).
    func macs() -> [CommMac] {
        return LabNetwork.shared.commPeers().map { CommMac(id: $0.id, name: $0.name, host: $0.host, port: $0.port, ok: $0.ok) }
    }

    // MARK: Sending

    /// How the other Macs find `path` (main thread; from the volumes in memory, nothing is read): a path on
    /// a share as server / share / rest; on a Mac in server mode, a path inside a folder it shares the same
    /// way, under its share name. nil: on this Mac's own disk.
    static func sharePath(_ path: String) -> LabSharePath? {
        if let sp = LabSharePath.from(path, volumes: VolumeRegistry.shared.volumes) { return sp }
        for s in LabNetwork.shared.servedShares {
            var root = s.path
            while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
            if path == root { return LabSharePath(host: ArchiveSharing.computerName, share: s.name, rel: "") }
            if path.hasPrefix(root + "/") {
                return LabSharePath(host: ArchiveSharing.computerName, share: s.name, rel: String(path.dropFirst(root.count + 1)))
            }
        }
        return nil
    }

    static func item(path: String, isDir: Bool) -> CommItem {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return CommItem(path: p, isDir: isDir, share: sharePath(p))
    }

    /// Sends `text` and `items` to `mac` (nil = All). Returns false when there is nothing to send.
    @discardableResult
    func send(text: String, items: [CommItem], to mac: CommMac?) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty && items.isEmpty { return false }
        let me = LabNetwork.shared.identity
        var m = CommMessage(id: UUID().uuidString, time: Date().timeIntervalSince1970, fromID: me.id, fromName: me.name,
                            toID: mac?.id ?? "", toName: mac?.name ?? "All", text: t, items: items)
        m.outgoing = true
        m.state = "sending"
        history = CommHistory.adding(m, to: history)
        changed()
        let targets = mac.map { [$0] } ?? macs().filter { $0.ok }
        App.log.info("COMM sending to \(mac == nil ? "all" : "one Mac") (\(targets.count) Mac(s), \(items.count) path(s)\(m.alert != nil ? ", message box" : ""))")
        let wire = m.wire, id = m.id
        let group = DispatchGroup()
        let lock = NSLock()
        var failed: [String] = []
        var delivered = 0
        for target in targets {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let r = LabClient.call(host: target.host, port: target.port, me: me, method: "comm.send",
                                       params: ["message": wire], timeout: 5)
                var ok = false
                if case .ok(let res, _, _) = r { ok = res["ok"] as? Bool ?? false }
                lock.lock()
                if ok { delivered += 1 } else { failed.append(target.name) }
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard let i = self.history.firstIndex(where: { $0.id == id && $0.outgoing }) else { return }
            self.history[i].state = "sent"
            self.history[i].delivered = delivered
            self.history[i].failed = failed.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            if !failed.isEmpty { App.log.info("W-COMM-1 a message did not reach \(failed.count) Mac(s)") }
            self.changed()
        }
        return true
    }

    // MARK: Receiving

    /// "comm.send" from another PhotoLab that proved the lab code (worker thread). Who sent it is taken
    /// from the proven connection, not from the message.
    static func received(_ params: [String: Any], peerID: String, peerName: String) -> [String: Any] {
        guard var m = (params["message"] as? [String: Any]).flatMap({ CommMessage($0) }) else { return ["ok": false] }
        m.fromID = peerID
        m.fromName = peerName
        m.outgoing = false
        m.state = "sent"
        m.failed = []
        DispatchQueue.main.async { CommCenter.shared.arrived(m) }
        return ["ok": true]
    }

    private func arrived(_ m: CommMessage) {
        if history.contains(where: { $0.id == m.id && !$0.outgoing }) { return }
        history = CommHistory.adding(m, to: history)
        let open = CommWindow.isOpen
        if !(open && NSApp.isActive && CommWindow.isKey) { unread += 1 }
        changed()
        App.log.info("COMM a message came in (\(m.items.count) path(s))")
        if let a = m.alert {
            CommAlert.shared.show(a, from: m.fromName, time: m.time)
        } else if open && NSApp.isActive {
            // The Comm window is there to read.
        } else {
            // alpha.93 (user): over every app - also when the Comm window is open behind another app.
            CommToast.shared.show(m)
        }
    }
}

// MARK: - The toast (top right, over every app, until dismissed or after a while)

final class CommToast: NSObject {
    static let shared = CommToast()
    /// How long it stays (seconds) after the last message.
    static let showFor: TimeInterval = 45
    static let level = NSWindow.Level.statusBar

    private var panel: NSPanel?
    private let title = NSTextField(labelWithString: "")
    private let body = NSTextField(labelWithString: "")
    private var hideTimer: Timer?
    private var count = 0

    private func build() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 96),
                        styleMask: [.titled, .utilityWindow, .nonactivatingPanel, .hudWindow], backing: .buffered, defer: false)
        p.title = "Comm"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        // alpha.93 (user): over everything - every app's windows and floating palettes, full-screen apps and
        // every desktop (the status-bar level; only menus and the screen saver are higher).
        p.level = CommToast.level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = p.contentView!
        title.font = NSFont.boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingTail
        body.font = NSFont.systemFont(ofSize: 11)
        body.textColor = .secondaryLabelColor
        body.lineBreakMode = .byTruncatingTail
        body.maximumNumberOfLines = 2
        let open = NSButton(title: "Open Comm", target: self, action: #selector(openComm(_:)))
        let dismiss = NSButton(title: "Dismiss", target: self, action: #selector(dismiss(_:)))
        open.keyEquivalent = "\r"
        for b in [open, dismiss] { b.controlSize = .small; b.bezelStyle = .rounded }
        for x in [title, body, open, dismiss] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        for l in [title, body] {
            l.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        }
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 340),
            title.topAnchor.constraint(equalTo: v.topAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            title.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            open.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 8),
            open.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            open.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -8),
            dismiss.centerYAnchor.constraint(equalTo: open.centerYAnchor),
            dismiss.trailingAnchor.constraint(equalTo: open.leadingAnchor, constant: -6),
        ])
        return p
    }

    func show(_ m: CommMessage) {
        if panel == nil { panel = build() }
        guard let p = panel else { return }
        count = p.isVisible ? count + 1 : 1
        title.stringValue = count > 1 ? "\(count) new messages - latest from \(m.fromName)" : "From \(m.fromName)"
        var parts: [String] = []
        if !m.text.isEmpty { parts.append(CommText.shown(m.text)) }
        if m.items.count == 1 { parts.append(m.items[0].name) } else if m.items.count > 1 { parts.append("\(m.items.count) paths") }
        body.stringValue = parts.joined(separator: " - ")
        p.layoutIfNeeded()
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        p.setFrameOrigin(NSPoint(x: screen.maxX - p.frame.width - 16, y: screen.maxY - p.frame.height - 16))
        p.level = CommToast.level
        p.orderFrontRegardless()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: CommToast.showFor, repeats: false) { [weak self] _ in self?.hide() }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        panel?.orderOut(nil)
        count = 0
    }

    @objc private func openComm(_ sender: Any?) {
        hide()
        CommWindow.show()
    }

    @objc private func dismiss(_ sender: Any?) { hide() }
}

// MARK: - The message box for "[...]" messages (over everything, until OK)

private final class CommAlertWindow: NSWindow {
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return true }
}

final class CommAlert: NSObject {
    static let shared = CommAlert()

    private struct Pending { var text: String; var from: String; var time: Double }
    private var waiting: [Pending] = []
    private var shades: [NSWindow] = []
    private var card: CommAlertWindow?
    private var observers: [NSObjectProtocol] = []

    private static let level = NSWindow.Level.screenSaver

    func show(_ text: String, from: String, time: Double) {
        waiting.append(Pending(text: text, from: from, time: time))
        if card == nil { next() }
    }

    private func next() {
        guard !waiting.isEmpty else { close(); return }
        let a = waiting.removeFirst()
        App.log.info("COMM a message box is shown")
        if shades.isEmpty { makeShades() }
        if observers.isEmpty {
            let nc = NotificationCenter.default
            // Someone switches to another app while the box is up: back to the box (the shades keep the
            // screen covered anyway; this gives it the keyboard again).
            observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard let s = self, let c = s.card else { return }
                    NSApp.activate(ignoringOtherApps: true)
                    c.makeKeyAndOrderFront(nil)
                }
            })
            observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                guard let s = self, s.card != nil else { return }
                for w in s.shades { w.orderOut(nil) }
                s.shades = []
                s.makeShades()
                s.centre()
            })
        }
        card?.orderOut(nil)
        card = makeCard(a)
        centre()
        NSApp.activate(ignoringOtherApps: true)
        card?.makeKeyAndOrderFront(nil)
        NSSound.beep()
    }

    private func makeShades() {
        for s in NSScreen.screens {
            let w = NSWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.isOpaque = false
            w.backgroundColor = NSColor.black.withAlphaComponent(0.45)
            w.level = CommAlert.level
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.ignoresMouseEvents = false
            w.hasShadow = false
            w.setFrame(s.frame, display: false)
            w.orderFrontRegardless()
            shades.append(w)
        }
    }

    private func makeCard(_ a: Pending) -> CommAlertWindow {
        let w = CommAlertWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 200), styleMask: .borderless,
                                backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = NSWindow.Level(rawValue: CommAlert.level.rawValue + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.hasShadow = true
        let tm = ThemeManager.shared
        w.appearance = tm.appearance
        let box = CommBox()        // alpha.87: colours worked out when drawn, from the theme
        box.radius = 14
        w.contentView = box
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        let who = NSTextField(labelWithString: "Message from \(a.from.isEmpty ? "another PhotoLab" : a.from) - \(f.string(from: Date(timeIntervalSince1970: a.time)))")
        who.font = NSFont.systemFont(ofSize: 12)
        who.textColor = tm.secondaryText
        let text = NSTextField(wrappingLabelWithString: a.text)
        text.font = NSFont.boldSystemFont(ofSize: 22)
        text.textColor = tm.text
        text.alignment = .center
        text.preferredMaxLayoutWidth = 472
        let ok = NSButton(title: "OK", target: self, action: #selector(acknowledge(_:)))
        ok.keyEquivalent = "\r"
        ok.bezelStyle = .rounded
        let stack = NSStackView(views: [who, text, ok])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 520),
            ok.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
        ])
        let size = stack.fittingSize
        w.setContentSize(NSSize(width: 520, height: max(140, size.height)))
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        w.initialFirstResponder = ok
        return w
    }

    private func centre() {
        guard let c = card else { return }
        let s = (NSScreen.main ?? NSScreen.screens.first)?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        c.setFrameOrigin(NSPoint(x: s.midX - c.frame.width / 2, y: s.midY - c.frame.height / 2 + s.height * 0.08))
    }

    @objc private func acknowledge(_ sender: Any?) {
        App.log.info("COMM a message box was acknowledged")
        next()
    }

    private func close() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        card?.orderOut(nil)
        card = nil
        for w in shades { w.orderOut(nil) }
        shades = []
    }
}
