// TransferToast.swift  (PhotoLab, from PhotoLab 2's transfers panel)
// Copies, moves and FTP transfers in a small panel at the bottom right of the screen (a "toaster"):
// what is being copied, one bar, the bytes and time left, Stop, and Details... which opens the full
// Copies window. It does not take the keyboard and goes away a moment after everything is finished.
// Window > "Copy Progress": Small Panel (default) or Copies Window (Find's, opened by itself).

import AppKit

final class TransferToast: NSObject {
    static let shared = TransferToast()

    /// "toast" (default) or "window".
    static var style: String {
        get { return UserDefaults.standard.string(forKey: "transferProgressStyle") ?? "toast" }
        set { UserDefaults.standard.set(newValue, forKey: "transferProgressStyle") }
    }

    private var panel: NSPanel?
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let detailsButton = NSButton(title: "Details\u{2026}", target: nil, action: nil)
    private var timer: Timer?
    private var hideAt: Date?

    private func build() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 92),
                        styleMask: [.titled, .utilityWindow, .nonactivatingPanel, .hudWindow], backing: .buffered, defer: false)
        p.title = "Copying"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.level = .floating
        let v = p.contentView!
        title.font = NSFont.boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingMiddle
        detail.font = NSFont.systemFont(ofSize: 11)
        detail.textColor = NSColor.secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = false
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        stopButton.controlSize = .small
        stopButton.bezelStyle = .rounded
        detailsButton.target = self
        detailsButton.action = #selector(details(_:))
        detailsButton.controlSize = .small
        detailsButton.bezelStyle = .rounded
        for x in [title, detail, bar, stopButton, detailsButton] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        // alpha.64 (user: long text pushed the panel half off the screen): the panel keeps its width and long
        // names are shortened in the middle instead of widening it.
        for l in [title, detail] {
            l.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
            l.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 100), for: .horizontal)
            l.cell?.truncatesLastVisibleLine = true
        }
        let fixedWidth = v.widthAnchor.constraint(equalToConstant: 360)
        fixedWidth.priority = .required
        NSLayoutConstraint.activate([
            fixedWidth,
            title.topAnchor.constraint(equalTo: v.topAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            title.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            bar.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            detail.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -8),
            detailsButton.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            detailsButton.centerYAnchor.constraint(equalTo: detail.centerYAnchor),
            stopButton.trailingAnchor.constraint(equalTo: detailsButton.leadingAnchor, constant: -6),
            stopButton.centerYAnchor.constraint(equalTo: detail.centerYAnchor),
        ])
        return p
    }

    /// A copy started (CopiesCenter): show the panel while anything runs.
    func taskStarted() {
        if panel == nil { panel = build() }
        guard let p = panel else { return }
        hideAt = nil
        if !p.isVisible {
            placeOnScreen()
            p.orderFront(nil)
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.update() }
        }
        update()
    }

    /// Bottom right of the screen, wholly on it (also after its text changed).
    private func placeOnScreen() {
        guard let p = panel else { return }
        let screen = (p.screen ?? NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let f = p.frame
        let x = min(max(screen.minX + 16, screen.maxX - f.width - 16), screen.maxX - f.width)
        let y = max(screen.minY + 16, min(f.minY, screen.maxY - f.height))
        if !p.isVisible || f.maxX > screen.maxX || f.minX < screen.minX || f.minY < screen.minY {
            p.setFrameOrigin(NSPoint(x: x, y: p.isVisible ? y : screen.minY + 16))
        }
    }

    private func update() {
        guard let p = panel else { return }
        defer { if p.isVisible { placeOnScreen() } }
        let running = CopiesCenter.shared.tasks.filter { $0.state == "running" }
        if running.isEmpty {
            if hideAt == nil {
                hideAt = Date().addingTimeInterval(2.5)
                let last = CopiesCenter.shared.tasks.last
                title.stringValue = last.map { "Done: " + $0.title } ?? "Done"
                detail.stringValue = last?.resultLine ?? ""
                bar.doubleValue = 1
                stopButton.isEnabled = false
            } else if Date() >= hideAt! {
                p.orderOut(nil)
                timer?.invalidate(); timer = nil
                hideAt = nil
            }
            return
        }
        stopButton.isEnabled = true
        let t = running[0]
        let s = t.progress.state()
        title.stringValue = running.count > 1 ? "\(t.title)  (+\(running.count - 1) more)" : t.title
        if t.indeterminate || s.bytesTotal <= 0 {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            detail.stringValue = s.name.isEmpty ? "Working\u{2026}" : Paths.lastComponent(s.name)
        } else {
            // alpha.129 (user: a 57 GB folder copy showed no progress here, only in Details): bytesDone grows
            // only when a whole item (a whole folder) is finished. Like the Copies window, count the files
            // finished inside the item being copied and the size so far of the file being written now (one
            // quick look at one local file; a folder's unfinished copy is not walked here).
            var cur: Int64 = 0
            if let inner = s.innerCopy {
                let now = Date()
                if now.timeIntervalSince(t.partialCheckedAt) > 0.25 && !VolumeRegistry.shared.treatAsNetwork(inner) {
                    var e: Int32 = 0
                    t.partialBytes = Sys.lstatInfo(inner, &e).map { $0.isDirectory ? 0 : $0.size } ?? 0
                    t.partialCheckedAt = now
                }
                cur = s.innerBytesDone + min(t.partialBytes, s.innerSize)
            } else if s.currentDone > 0 {
                cur = s.currentDone
            } else if s.partial != nil {
                cur = t.partialBytes            // measured by the Copies window when it is open
            }
            let done = s.bytesDone + min(cur, s.currentTotal > 0 ? s.currentTotal : cur)
            bar.isIndeterminate = false
            bar.stopAnimation(nil)
            bar.doubleValue = Double(done) / Double(max(1, s.bytesTotal))
            let fileNo = min(s.filesTotal, s.filesDone + s.innerFilesDone + (s.name.isEmpty ? 0 : 1))
            let file = s.filesTotal > 0 ? "File \(max(1, fileNo)) of \(s.filesTotal)" : ""
            detail.stringValue = [file, Listing.sizeText(done) + " of " + Listing.sizeText(s.bytesTotal)]
                .filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    @objc private func stop(_ sender: Any?) {
        for t in CopiesCenter.shared.tasks where t.state == "running" {
            if let f = t.onStop { f() } else { t.cancel.value = 1 }
        }
    }

    @objc private func details(_ sender: Any?) {
        CopyQueueWindowController.show(focus: true)
    }
}
