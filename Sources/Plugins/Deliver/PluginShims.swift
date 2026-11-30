// PluginShims.swift - Deliver plugin: PhotoLab's theme as far as its windows need it.

import AppKit

final class ThemeManager {
    static let shared = ThemeManager()
    var appearance: NSAppearance? {
        switch PluginKit.shared.appearance {
        case "dark"?: return NSAppearance(named: .vibrantDark)
        case "light"?: return NSAppearance(named: .aqua)
        default: return nil
        }
    }
}
