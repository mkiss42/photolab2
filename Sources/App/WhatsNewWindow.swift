// WhatsNewWindow.swift - alpha.142 (user): after an update, a short "What's new" note from the release notes
// (CHANGES.md, bundled), without the testers' checklists. Help > What's New... shows the latest ones any time.

import AppKit

final class WhatsNewWindow: NSObject, NSWindowDelegate {
    static let seenKey = "whatsNewSeenVersion"
    private static var shown: WhatsNewWindow?
    private var window: NSWindow?

    /// All the release notes in the app, or [].
    static func allSections() -> [WhatsNewSection] {
        guard let p = Bundle.main.path(forResource: "CHANGES", ofType: "md"),
            let md = try? String(contentsOfFile: p, encoding: .utf8) else { return [] }
        return WhatsNewText.sections(md)
    }

    /// At start: when this is a newer version than the one last started, its notes (and those skipped since).
    /// The very first start shows nothing (it only remembers the version).
    static func showIfUpdated() {
        let d = UserDefaults.standard
        let seen = d.string(forKey: seenKey)
        d.set(App.version, forKey: seenKey)
        let list = WhatsNewText.since(allSections(), seen: seen, current: App.version)
        if list.isEmpty { return }
        App.log.info("What's new shown: \(list.count) release(s) since the last start")
        show(list, updated: true)
    }

    /// Help > What's New...: the latest few.
    static func showLatest() {
        let list = Array(allSections().prefix(8))
        if list.isEmpty { NSSound.beep(); return }
        show(list, updated: false)
    }

    private static func show(_ list: [WhatsNewSection], updated: Bool) {
        shown?.window?.close()
        let w = WhatsNewWindow()
        w.build(list, updated: updated)
        shown = w
    }

    /// The notes as styled text: a heading per release, bullets, **bold**; `code` shown plain.
    static func text(_ list: [WhatsNewSection]) -> NSAttributedString {
        let tm = ThemeManager.shared
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 13), bold = NSFont.boldSystemFont(ofSize: 13)
        let head = NSFont.boldSystemFont(ofSize: 15)
        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 6
        para.headIndent = 14
        para.firstLineHeadIndent = 0
        let headPara = NSMutableParagraphStyle()
        headPara.paragraphSpacing = 6
        headPara.paragraphSpacingBefore = 14
        for s in list {
            out.append(NSAttributedString(string: s.version + (s.title.isEmpty ? "" : "  \u{2014}  " + s.title) + "\n",
                                          attributes: [.font: head, .foregroundColor: tm.text, .paragraphStyle: headPara]))
            // lines joined into paragraphs: a bullet starts one, an indented line continues it, a blank line ends it
            var paras: [String] = []
            for l in s.lines {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { paras.append(""); continue }
                if (l.hasPrefix("  ") || l.hasPrefix("\t")) && !t.hasPrefix("- "), let last = paras.last, !last.isEmpty {
                    paras[paras.count - 1] = last + " " + t
                } else {
                    paras.append(t.hasPrefix("- ") ? "\u{2022} " + t.dropFirst(2) : t)
                }
            }
            for p in paras where !p.isEmpty {
                let line = NSMutableAttributedString()
                let plain = p.replacingOccurrences(of: "`", with: "")
                // **bold** runs
                let parts = plain.components(separatedBy: "**")
                for (i, part) in parts.enumerated() where !part.isEmpty {
                    line.append(NSAttributedString(string: part, attributes: [.font: i % 2 == 1 ? bold : body, .foregroundColor: tm.text,
                                                                               .paragraphStyle: para]))
                }
                line.append(NSAttributedString(string: "\n", attributes: [.font: body, .paragraphStyle: para]))
                out.append(line)
            }
        }
        return out
    }

    private func build(_ list: [WhatsNewSection], updated: Bool) {
        let tm = ThemeManager.shared
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = updated ? "What's New in PhotoLab \(App.version)" : "What's New in PhotoLab"
        w.appearance = tm.appearance
        w.backgroundColor = tm.background
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 420, height: 300)
        w.delegate = self
        let sv = NSScrollView(frame: NSRect(x: 0, y: 52, width: 640, height: 508))
        sv.autoresizingMask = [.width, .height]
        sv.hasVerticalScroller = true
        sv.drawsBackground = false
        let tv = NSTextView(frame: sv.bounds)
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 18, height: 14)
        tv.autoresizingMask = [.width]
        tv.textStorage?.setAttributedString(WhatsNewWindow.text(list))
        sv.documentView = tv
        let note = NSTextField(labelWithString: updated ? "Shown once after each update. Help > What's New... shows it again." : "The latest releases.")
        note.font = tm.smallFont
        note.textColor = tm.secondaryText
        note.frame = NSRect(x: 20, y: 18, width: 420, height: 16)
        note.autoresizingMask = [.maxXMargin]
        let ok = NSButton(title: "OK", target: self, action: #selector(close(_:)))
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        ok.frame = NSRect(x: 640 - 100, y: 12, width: 84, height: 30)
        ok.autoresizingMask = [.minXMargin]
        w.contentView?.addSubview(sv)
        w.contentView?.addSubview(note)
        w.contentView?.addSubview(ok)
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
    }

    @objc private func close(_ sender: Any?) { window?.close() }

    func windowWillClose(_ notification: Notification) {
        if WhatsNewWindow.shown === self { DispatchQueue.main.async { WhatsNewWindow.shown = nil } }
    }
}
