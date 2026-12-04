// main.swift - PhotoLab Contact Sheet (alpha.95): PhotoLab's second Dock icon.
// A tiny app inside PhotoLab.app (Contents/Helpers/PhotoLab Contact Sheet.app) that PhotoLab starts and
// stops with itself (Settings > General can turn it off). Its only job: what is dropped on its Dock icon
// opens in a contact sheet tab in PhotoLab - a folder as itself, a file as its folder with the file
// selected (as Photo Mechanic does). Clicking the icon brings PhotoLab forward.
//
// It never reads or changes a file: the dropped paths are handed to PhotoLab as they are, by a
// distributed notification (com.smp.photolab.sheetdock.open, userInfo "paths"). Started on its own (kept
// in the Dock), it starts PhotoLab and hands the paths over once PhotoLab says it is ready. It quits
// when PhotoLab quits (or stops unexpectedly).

import AppKit

let photoLabID = "com.smp.photolab"
let openName = Notification.Name("com.smp.photolab.sheetdock.open")
let readyName = Notification.Name("com.smp.photolab.sheetdock.ready")
let quitName = Notification.Name("com.smp.photolab.sheetdock.quit")
let clickedName = Notification.Name("com.smp.photolab.sheetdock.clicked")
let newSheetName = Notification.Name("com.smp.photolab.sheetdock.newsheet")

final class SheetDockHelper: NSObject, NSApplicationDelegate {
    private var queued: [String] = []
    private var waitingForPhotoLab = false
    /// alpha.108: New Contact Sheet asked for before PhotoLab was ready.
    private var newSheetWanted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(photoLabReady(_:)), name: readyName, object: nil)
        dnc.addObserver(self, selector: #selector(quitAsked(_:)), name: quitName, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appTerminated(_:)),
                                                          name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        if photoLab() == nil { startPhotoLab() } else { deliver() }
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        sender.reply(toOpenOrPrint: .success)
        queued += filenames.filter { $0.hasPrefix("/") }
        deliver()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Clicked in the Dock (or Cmd-Tab): PhotoLab is the app to work in.
        guard queued.isEmpty, let p = photoLab() else { return }
        DistributedNotificationCenter.default().postNotificationName(clickedName, object: nil, userInfo: nil, deliverImmediately: true)
        p.activate(options: [.activateIgnoringOtherApps])
    }

    /// alpha.108 (user): right-click on the Contact Sheet icon - New Contact Sheet (an empty floating one).
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        let i = NSMenuItem(title: "New Contact Sheet", action: #selector(newSheet(_:)), keyEquivalent: "")
        i.target = self
        m.addItem(i)
        return m
    }

    @objc private func newSheet(_ sender: Any?) {
        newSheetWanted = true
        deliver()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        photoLab()?.activate(options: [.activateIgnoringOtherApps])
        return false
    }

    private func photoLab() -> NSRunningApplication? {
        return NSRunningApplication.runningApplications(withBundleIdentifier: photoLabID).first { !$0.isTerminated }
    }

    /// PhotoLab.app around this helper (Contents/Helpers/<this>.app), else the one Launch Services knows.
    private func photoLabURL() -> URL? {
        let up = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if Bundle(url: up)?.bundleIdentifier == photoLabID { return up }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: photoLabID)
    }

    private func startPhotoLab() {
        guard !waitingForPhotoLab, let url = photoLabURL() else { return }
        waitingForPhotoLab = true
        _ = try? NSWorkspace.shared.launchApplication(at: url, options: [], configuration: [:])
        // A PhotoLab that never says it is ready (an older one): hand the paths over anyway after a while.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let s = self, s.waitingForPhotoLab else { return }
            s.waitingForPhotoLab = false
            if s.photoLab() == nil { NSApp.terminate(nil) } else { s.deliver() }
        }
    }

    private func deliver() {
        guard !queued.isEmpty || newSheetWanted, !waitingForPhotoLab else { return }
        guard let p = photoLab() else { startPhotoLab(); return }
        if newSheetWanted {
            newSheetWanted = false
            DistributedNotificationCenter.default().postNotificationName(newSheetName, object: nil, userInfo: nil, deliverImmediately: true)
            p.activate(options: [.activateIgnoringOtherApps])
            if queued.isEmpty { return }
        }
        let paths = queued
        queued = []
        DistributedNotificationCenter.default().postNotificationName(openName, object: nil, userInfo: ["paths": paths], deliverImmediately: true)
        p.activate(options: [.activateIgnoringOtherApps])
    }

    @objc private func photoLabReady(_ n: Notification) {
        waitingForPhotoLab = false
        deliver()
    }

    @objc private func quitAsked(_ n: Notification) { NSApp.terminate(nil) }

    @objc private func appTerminated(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.bundleIdentifier == photoLabID, !waitingForPhotoLab else { return }
        if photoLab() == nil { NSApp.terminate(nil) }
    }
}

if CommandLine.arguments.contains("--version") {
    print("PhotoLab Contact Sheet " + ((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"))
    exit(0)
}
let app = NSApplication.shared
let helper = SheetDockHelper()
app.delegate = helper
app.run()
