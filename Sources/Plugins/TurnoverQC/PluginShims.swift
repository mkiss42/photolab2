// PluginShims.swift
// Turnover QC plugin (alpha.53): the few PhotoLab helpers its window used, as small stand-ins, so the
// code ported from the app inside PhotoLab stays as it was. Nothing here changes a file: every change
// is a request to PhotoLab (PluginKit host.* calls).

import AppKit

enum Paths {
    static func lastComponent(_ p: String) -> String { return (p as NSString).lastPathComponent }
    static func parent(_ p: String) -> String { return (p as NSString).deletingLastPathComponent }
    static func join(_ a: String, _ b: String) -> String { return (a as NSString).appendingPathComponent(b) }
}

enum Sys {
    static func exists(_ p: String) -> Bool { return FileManager.default.fileExists(atPath: p) }
}

typealias AtomicInt = PluginAtomicInt
typealias ThemedAlert = PluginAlert      // alpha.67: PhotoLab-style dialogs

func itemID(_ s: String) -> NSUserInterfaceItemIdentifier { return NSUserInterfaceItemIdentifier(rawValue: s) }

/// PhotoLab's theme, as far as the plugin's window needs it (light / dark from PhotoLab).
final class ThemeManager {
    static let shared = ThemeManager()
    var text: NSColor { return NSColor.labelColor }
    var secondaryText: NSColor { return NSColor.secondaryLabelColor }
    var appearance: NSAppearance? {
        switch PluginKit.shared.appearance {
        case "dark"?: return NSAppearance(named: .vibrantDark)
        case "light"?: return NSAppearance(named: .aqua)
        default: return nil
        }
    }
}

/// Logging goes to PhotoLab's log (ASCII, no file or folder names).
enum App {
    final class Log {
        func info(_ s: String) { PluginKit.shared.log(s) }
        func warn(_ s: String) { PluginKit.shared.log(s, warn: true) }
    }
    static let log = Log()
}
