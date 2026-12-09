// PluginShims.swift - Deliver plugin: PhotoLab's theme as far as its windows need it.

import AppKit

final class ThemeManager {
    static let shared = ThemeManager()
    // alpha.142: PhotoLab's own appearance (dark text fields drawn dark, PluginKit.nsAppearance) and colours
    var appearance: NSAppearance? { return PluginKit.shared.nsAppearance }
    var background: NSColor { return PluginStyler.background }
    var text: NSColor { return PluginStyler.text }
    var secondaryText: NSColor { return PluginStyler.secondaryText }
}
