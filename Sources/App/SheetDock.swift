// SheetDock.swift  (PhotoLab alpha.95: the second Dock icon)
// Users drop things on Photo Mechanic's Dock icon and expect a contact sheet. PhotoLab's own icon keeps
// opening a window (as it does now); a second icon - "PhotoLab Contact Sheet", a small app inside
// PhotoLab.app (Sources/Helpers/SheetDock) - opens what is dropped on it in a contact sheet tab: a folder
// as itself, a file as its folder with the file selected.
//
// PhotoLab starts the helper at launch (unless Settings > General says no; on by default) without
// bringing it forward, and stops it at quit; the helper also quits by itself when PhotoLab is gone.
// The helper hands the dropped paths over by a distributed notification; PhotoLab looks at them off the
// main thread (folder or file) and opens them as Open in Contact Sheet does (a folder already open in a
// tab goes to that tab). Nothing is changed.

import AppKit

enum SheetDock {
    static let helperID = "com.smp.photolab.sheetdock"
    static let openName = Notification.Name("com.smp.photolab.sheetdock.open")
    static let readyName = Notification.Name("com.smp.photolab.sheetdock.ready")
    static let quitName = Notification.Name("com.smp.photolab.sheetdock.quit")
    static let clickedName = Notification.Name("com.smp.photolab.sheetdock.clicked")
    /// alpha.108: the helper's Dock menu - New Contact Sheet.
    static let newSheetName = Notification.Name("com.smp.photolab.sheetdock.newsheet")
    private static let key = "sheetDockIcon"
    private static var observing = false

    /// Settings > General: the second Dock icon (on by default).
    static var enabled: Bool {
        get { return UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            App.log.info("Contact Sheet Dock icon: \(newValue ? "ON" : "OFF")")
            if newValue { launch() } else { stop() }
        }
    }

    static var helperURL: URL {
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PhotoLab Contact Sheet.app", isDirectory: true)
    }

    /// At launch: listen for the helper, then start it (when on).
    static func start() {
        if !observing {
            observing = true
            let dnc = DistributedNotificationCenter.default()
            dnc.addObserver(forName: openName, object: nil, queue: .main) { n in
                guard enabled else { return }
                let paths = (n.userInfo?["paths"] as? [String] ?? []).filter { $0.hasPrefix("/") }
                if !paths.isEmpty { open(paths) }
            }
            dnc.addObserver(forName: clickedName, object: nil, queue: .main) { _ in
                guard enabled else { return }
                NSApp.activate(ignoringOtherApps: true)
            }
            dnc.addObserver(forName: newSheetName, object: nil, queue: .main) { _ in
                guard enabled, let d = NSApp.delegate as? AppDelegate else { return }
                d.newEmptyContactSheet()
            }
        }
        if enabled { launch() } else { stop() }
    }

    private static func launch() {
        let url = helperURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            App.log.info("W-DOCK-1 the Contact Sheet Dock icon is not inside this PhotoLab")
            return
        }
        do {
            _ = try NSWorkspace.shared.launchApplication(at: url, options: [.withoutActivation], configuration: [:])
        } catch {
            App.log.info("W-DOCK-2 the Contact Sheet Dock icon did not start (\(error.localizedDescription))")
            return
        }
        // It may already have been running (kept in the Dock, it started PhotoLab): it waits for this.
        DistributedNotificationCenter.default().postNotificationName(readyName, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// At quit, or turned off.
    static func stop() {
        DistributedNotificationCenter.default().postNotificationName(quitName, object: nil, userInfo: nil, deliverImmediately: true)
        for a in NSRunningApplication.runningApplications(withBundleIdentifier: helperID) { a.terminate() }
    }

    /// Dropped on the second icon: folders in a contact sheet tab each, files in their folder's tab, selected.
    static func open(_ paths: [String]) {
        App.log.info("Contact Sheet Dock icon: \(paths.count) item(s) dropped")
        DispatchQueue.global(qos: .userInitiated).async {
            var e: Int32 = 0
            let kinds = paths.map { ($0, Sys.statInfo($0, &e)?.isDirectory ?? false) }
            DispatchQueue.main.async {
                guard let d = NSApp.delegate as? AppDelegate else { return }
                var byFolder: [String: [String]] = [:]
                var order: [String] = []
                for (p, isDir) in kinds {
                    var path = p
                    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
                    let folder = isDir ? path : Paths.parent(path)
                    if byFolder[folder] == nil { order.append(folder); byFolder[folder] = [] }
                    if !isDir { byFolder[folder]?.append(Paths.lastComponent(path)) }
                }
                for f in order.prefix(12) { d.openContactSheet(f, select: byFolder[f] ?? [], newTab: true) }
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
