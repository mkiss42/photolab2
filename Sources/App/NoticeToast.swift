// NoticeToast.swift
// alpha.122 (user): what finished - a copy, a move, a replace, a metadata write - is reported without a
// dialog to click away: a small panel at the bottom right of the window, which goes by itself after a few
// seconds (longer when there is something to read), or with Dismiss. It never takes the keyboard. Dialogs
// stay for what failed (something was not done) and for questions. The whole report is in the log as before.

import AppKit

final class NoticeToast: NSObject {
    static let shared = NoticeToast()

    private var panel: NSPanel?
    private let title = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private var hideTimer: Timer?

    private func build() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 90),
                        styleMask: [.titled, .utilityWindow, .nonactivatingPanel, .hudWindow], backing: .buffered, defer: false)
        p.title = "PhotoLab"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.level = .floating
        let v = p.contentView!
        title.font = NSFont.boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingTail
        body.font = NSFont.systemFont(ofSize: 11)
        body.textColor = .secondaryLabelColor
        body.maximumNumberOfLines = 6
        body.lineBreakMode = .byTruncatingTail
        let dismiss = NSButton(title: "Dismiss", target: self, action: #selector(dismiss(_:)))
        dismiss.controlSize = .small
        dismiss.bezelStyle = .rounded
        for x in [title, body, dismiss] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        title.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        body.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 360),
            title.topAnchor.constraint(equalTo: v.topAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            title.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            body.widthAnchor.constraint(equalToConstant: 336),
            dismiss.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 8),
            dismiss.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            dismiss.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -8),
        ])
        return p
    }

    /// Shows `title` and `text` (at most 6 lines; the rest is in the log) near the bottom right of `window`
    /// (or of the main screen), for 6 seconds, 15 when `important`.
    func show(_ titleText: String, _ text: String, in window: NSWindow?, important: Bool = false) {
        if panel == nil { panel = build() }
        guard let p = panel else { return }
        title.stringValue = titleText
        var lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if lines.count > 6 { lines = Array(lines.prefix(5)) + ["\u{2026} (the rest is in the log)"] }
        body.stringValue = lines.joined(separator: "\n")
        body.isHidden = lines.isEmpty
        p.contentView?.layoutSubtreeIfNeeded()
        let fit = p.contentView?.fittingSize ?? NSSize(width: 360, height: 90)
        p.setContentSize(NSSize(width: 360, height: fit.height))
        let area: NSRect
        if let w = window, w.isVisible { area = w.frame } else { area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800) }
        p.setFrameOrigin(NSPoint(x: area.maxX - p.frame.width - 16, y: area.minY + 40))
        p.orderFrontRegardless()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: important ? 15 : 6, repeats: false) { [weak self] _ in self?.hide() }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        panel?.orderOut(nil)
    }

    @objc private func dismiss(_ sender: Any?) { hide() }
}
