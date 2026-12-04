// WindowLevels.swift - alpha.67 (the user: "plugin windows and any other dialog or choose window that
// gets opened through PhotoLab should always stay on top and never be able to be hidden behind the main
// PhotoLab window ... the user should be able to interact with the PhotoLab window").
// Every PhotoLab window that is not a browser window (dialogs, Rename, Metadata Template, Copy Queue,
// Info, Settings, the face and ingest windows ...) floats above the browser windows while PhotoLab is the
// active app, and goes back to the normal level when another app is in front - like a palette, so it
// never covers Photoshop. Choose windows and alerts run one level higher (modal panel). Plugin windows
// (other programs) do the same on their side (PluginKit.watchWindows).

import AppKit

enum WindowLevels {
    private static var observers: [NSObjectProtocol] = []

    static func start() {
        if !observers.isEmpty { return }
        let nc = NotificationCenter.default
        for n in [NSApplication.didUpdateNotification, NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { _ in apply() })
        }
    }

    /// Only windows at the normal or floating level are touched; menus, panels at other levels, sheets,
    /// full-screen windows and the browser windows themselves are left alone.
    static func floats(_ w: NSWindow) -> Bool {
        if w.windowController is BrowserWindowController { return false }
        // alpha.90 (user): the Comm window is an ordinary window - other windows can go in front of it.
        // (New messages still show the Comm toast, which stays on top.)
        // alpha.108 (user): unless its Keep on top box is on - then it floats above PhotoLab's own windows like
        // the other palettes (normal again while another app is in front; the toast still shows then).
        if w.windowController is CommWindow {
            if CommWindow.keepOnTop { return w.level == .normal || w.level == .floating }
            if w.level == .floating { w.level = .normal }
            return false
        }
        if w.sheetParent != nil || w.styleMask.contains(.fullScreen) || !w.styleMask.contains(.titled) { return false }
        return w.level == .normal || w.level == .floating
    }

    static func apply() {
        let target: NSWindow.Level = NSApp.isActive ? .floating : .normal
        for w in NSApp.windows where w.isVisible && floats(w) && w.level != target {
            w.level = target
        }
    }
}
