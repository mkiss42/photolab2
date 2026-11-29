// ArchiveSharing.swift
// 1.0.0-alpha.25 Archives server mode, the Mac side:
//  - the tick box on the sidebar's Archives row shares this Mac's Archives (ArchiveServer, port 51843)
//    and announces it on the network (Bonjour, _photolab-arch._tcp);
//  - every PhotoLab looks for others sharing (Bonjour) and for Macs typed in Manage Indexes (other
//    subnets, e.g. "office-imac.local"); those appear in Archives as "On <Mac>" (ArchiveCatalog).
// Any PhotoLab on the office network may browse and search a shared Archives (user's choice); it is
// read-only. Logs carry no file, folder or host names.

import AppKit
import SystemConfiguration

final class ArchiveSharing: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
    static let shared = ArchiveSharing()

    private static let onKey = "archiveShare"
    private static let idKey = "archiveShareId"
    private static let macsKey = "archiveSharedMacs"

    private var published: NetService?
    private let browser = NetServiceBrowser()
    private var resolving: [NetService] = []
    private var found: [String: (host: String, port: Int, name: String)] = [:]   // by Bonjour name

    var isOn: Bool { return UserDefaults.standard.bool(forKey: ArchiveSharing.onKey) }

    /// This PhotoLab's share id (so it never lists itself).
    var shareId: String {
        if let s = UserDefaults.standard.string(forKey: ArchiveSharing.idKey), !s.isEmpty { return s }
        let s = UUID().uuidString
        UserDefaults.standard.set(s, forKey: ArchiveSharing.idKey)
        return s
    }

    /// Macs typed in by name ("host" or "host:port"), for other subnets.
    var typedMacs: [String] {
        get { return UserDefaults.standard.stringArray(forKey: ArchiveSharing.macsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: ArchiveSharing.macsKey); pushRemotes() }
    }

    var tooltip: String {
        if isOn {
            let port = ArchiveServer.shared.isRunning ? " (port \(ArchiveServer.shared.port))" : " - could not start"
            return "Sharing this Mac's Archives with the other PhotoLabs on the network\(port). Untick to stop."
        }
        return "Share this Mac's Archives: the other PhotoLabs on the network can browse and search these indexes (read-only), the searching is done here."
    }

    static var computerName: String {
        if let n = SCDynamicStoreCopyComputerName(nil, nil) as String?, !n.isEmpty { return n }
        return ProcessInfo.processInfo.hostName
    }

    /// At launch: look for other Macs sharing; share this one's if the box was ticked.
    func start() {
        let srv = ArchiveServer.shared
        srv.serverId = shareId
        srv.serverName = ArchiveSharing.computerName
        srv.version = App.version
        srv.log = { App.log.info($0) }
        ArchiveCatalog.shared.ownServerId = shareId
        browser.delegate = self
        browser.searchForServices(ofType: ArchiveNet.bonjourType, inDomain: "local.")
        pushRemotes()
        if isOn { serve(true) }
    }

    @objc func toggleFromSidebar(_ sender: NSButton) {
        let on = sender.state == .on
        UserDefaults.standard.set(on, forKey: ArchiveSharing.onKey)
        serve(on)
        sender.toolTip = tooltip
        if on && !ArchiveServer.shared.isRunning {
            sender.state = .off
            UserDefaults.standard.set(false, forKey: ArchiveSharing.onKey)
            let a = NSAlert()
            a.messageText = "Archives could not be shared"
            a.informativeText = "PhotoLab could not open its network port (another program may be using it). Nothing was changed; try again after restarting PhotoLab."
            a.runModal()
        }
    }

    private func serve(_ on: Bool) {
        let srv = ArchiveServer.shared
        if on {
            if !srv.isRunning && !srv.start(port: ArchiveNet.defaultPort) { _ = srv.start(port: 0) }
            guard srv.isRunning else { return }
            published?.stop()
            let ns = NetService(domain: "local.", type: ArchiveNet.bonjourType, name: srv.serverName, port: Int32(srv.port))
            ns.setTXTRecord(NetService.data(fromTXTRecord: ["id": Data(shareId.utf8), "v": Data(App.version.utf8)]))
            ns.delegate = self
            ns.publish()
            published = ns
        } else {
            published?.stop()
            published = nil
            srv.stop()
        }
    }

    // MARK: Finding the others

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        resolving.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        found[service.name] = nil
        resolving.removeAll { $0 === service }
        if !moreComing { pushRemotes() }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        defer { resolving.removeAll { $0 === sender } }
        if let txt = sender.txtRecordData(), let id = NetService.dictionary(fromTXTRecord: txt)["id"],
            String(data: id, encoding: .utf8) == shareId { return }          // this Mac's own share
        guard let host = sender.hostName, sender.port > 0 else { return }
        var h = host
        while h.hasSuffix(".") { h.removeLast() }
        found[sender.name] = (h, sender.port, sender.name)
        pushRemotes()
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving.removeAll { $0 === sender }
    }

    /// Tells Archives which Macs to ask (found + typed in), and shows the change in Archives panes.
    func pushRemotes() {
        var list = Array(found.values)
        for t in typedMacs {
            let parts = t.split(separator: ":")
            guard let host = parts.first.map(String.init), !host.isEmpty else { continue }
            let port = parts.count > 1 ? Int(parts[1]) ?? ArchiveNet.defaultPort : ArchiveNet.defaultPort
            list.append((host, port, host))
        }
        ArchiveCatalog.shared.setRemotes(list)
        App.log.info("Archives: \(found.count) Mac(s) found sharing, \(typedMacs.count) typed in")
        Archives.reloadRoots()
    }
}
