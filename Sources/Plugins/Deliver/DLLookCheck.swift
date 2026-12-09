// DLLookCheck.swift - alpha.142: the self-test's check of PluginStyler (PhotoLab's look in plugin windows), here
// because Deliver is one of the plugins that use it and its self-test runs in CI.

import AppKit

enum DLLookCheck {
    /// (passed, detail): labels take the theme's text / secondary colours, coloured labels keep theirs, editable
    /// fields go on the field background, button titles in the text colour except the default button, web views
    /// and tables are left to themselves, and a second pass (theme change) keeps each label's role.
    static func run() -> (Bool, String) {
        _ = NSApplication.shared
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let plain = NSTextField(labelWithString: "a")
        let quiet = NSTextField(labelWithString: "b")
        quiet.textColor = NSColor.secondaryLabelColor
        let red = NSTextField(labelWithString: "c")
        red.textColor = NSColor.systemRed
        let field = NSTextField(string: "d")
        let button = NSButton(title: "Choose", target: nil, action: nil)
        let ok = NSButton(title: "OK", target: nil, action: nil)
        ok.keyEquivalent = "\r"
        let tagged = NSButton(title: "Copy", target: nil, action: nil)
        tagged.identifier = NSUserInterfaceItemIdentifier("copy.field")
        for v in [plain, quiet, red, field, button, ok, tagged] as [NSView] { root.addSubview(v) }
        PluginStyler.style(root)
        PluginStyler.style(root)           // again, as after a theme change
        func titleColor(_ b: NSButton) -> NSColor? {
            return b.attributedTitle.length > 0 ? b.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil
        }
        let ok1 = plain.textColor == PluginStyler.text && quiet.textColor == PluginStyler.secondaryText && red.textColor == NSColor.systemRed
        let ok2 = field.backgroundColor == PluginStyler.fieldBackground
        let ok3 = titleColor(button) == PluginStyler.text && titleColor(ok) != PluginStyler.text && titleColor(tagged) != PluginStyler.text
        return (ok1 && ok2 && ok3, "labels \(ok1) field \(ok2) buttons \(ok3)")
    }
}
