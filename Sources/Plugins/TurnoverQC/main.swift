// main.swift - Turnover QC plugin (P27 as a plugin, alpha.53)
// PhotoLab starts this program when Turnover QC is opened from the Plugins grid or menu. Its start
// window takes a job folder (dropped from PhotoLab or the Finder, or chosen); each job opens in its own
// window. Reading the job is done here; every change (renames, metadata, embedding, Trash) is asked of
// PhotoLab, which does it through its checked file layer.

import AppKit

/// What PhotoLab answered to host.files.embedSidecars.
struct TQCEmbedResult {
    var embedded: [String] = []
    var failed: [(path: String, why: String)] = []
    var notes: [String] = []
    var cancelled = false
}

/// The start window: drop a job folder here, or choose one.
final class TQCStartWindow: NSWindowController {
    private static var shared: TQCStartWindow?

    static func show() {
        let c = shared ?? TQCStartWindow()
        shared = c
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 260), styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Turnover QC"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.appearance = ThemeManager.shared.appearance
        let drop = TQCDropView(frame: NSRect(x: 20, y: 64, width: 420, height: 176))
        drop.onDrop = { paths in TurnoverQCWindow.open(for: paths, from: nil) }
        w.contentView?.addSubview(drop)
        let choose = NSButton(title: "Choose Job Folder", target: self, action: #selector(choose(_:)))
        choose.bezelStyle = .rounded
        choose.sizeToFit()
        choose.frame.origin = NSPoint(x: 460 - 20 - choose.frame.width, y: 18)
        choose.keyEquivalent = "\r"
        w.contentView?.addSubview(choose)
        let paper = NSButton(title: "Paperwork\u{2026}", target: self, action: #selector(paperwork(_:)))
        paper.bezelStyle = .rounded
        paper.sizeToFit()
        paper.frame.origin = NSPoint(x: choose.frame.minX - 8 - paper.frame.width, y: 18)
        w.contentView?.addSubview(paper)
        let hint = NSTextField(labelWithString: "Settings: shared with the Turnover QC app on this Mac")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = NSColor.secondaryLabelColor
        hint.frame = NSRect(x: 20, y: 22, width: max(80, paper.frame.minX - 28), height: 16)
        hint.lineBreakMode = .byTruncatingTail
        w.contentView?.addSubview(hint)
        w.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func paperwork(_ sender: Any?) { TQCPaperworkWindow.show(loading: nil) }

    @objc private func choose(_ sender: Any?) {
        let p = NSOpenPanel()
        p.title = "Turnover QC"
        p.message = "Choose a job folder (the one with \u{201C}\(TQCConfig.rawsFolder)\u{201D} and \u{201C}\(TQCConfig.selectsFolder)\u{201D})."
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        guard let w = window else { return }
        p.beginSheetModal(for: w) { r in
            if r == .OK { TurnoverQCWindow.open(for: p.urls.map { $0.path }, from: w) }
        }
    }
}

/// "Drop a job folder here".
final class TQCDropView: NSView {
    var onDrop: (([String]) -> Void)?
    var onClick: (() -> Void)?
    var title = "Drop a job folder here" { didSet { needsDisplay = true } }
    var subtitle = "from PhotoLab or the Finder \u{2014} or a picture inside one" { didSet { needsDisplay = true } }
    private var hot = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType"), NSPasteboard.PasteboardType(rawValue: "public.file-url")])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        path.lineWidth = 2
        path.setLineDash([7, 5], count: 2, phase: 0)
        (hot ? NSColor.keyboardFocusIndicatorColor : NSColor.tertiaryLabelColor).setStroke()
        if hot { NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.08).setFill(); path.fill() }
        path.stroke()
        let title = self.title as NSString
        let sub = self.subtitle as NSString
        let ta: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.labelColor]
        let sa: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        let ts = title.size(withAttributes: ta), ss = sub.size(withAttributes: sa)
        title.draw(at: NSPoint(x: (bounds.width - ts.width) / 2, y: bounds.midY + 2), withAttributes: ta)
        sub.draw(at: NSPoint(x: (bounds.width - ss.width) / 2, y: bounds.midY - ss.height - 4), withAttributes: sa)
    }

    private func paths(_ info: NSDraggingInfo) -> [String] {
        let pb = info.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.map { $0.path }
        }
        return pb.propertyList(forType: NSPasteboard.PasteboardType(rawValue: "NSFilenamesPboardType")) as? [String] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hot = !paths(sender).isEmpty
        return hot ? .generic : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false }
    override func mouseUp(with event: NSEvent) { onClick?() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hot = false
        let p = paths(sender)
        if p.isEmpty { return false }
        onDrop?(p)
        return true
    }
}

let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1"
PluginApp.run(name: "Turnover QC", version: version, onRun: { _ in TQCStartWindow.show() }, selfTest: { TQCSelfTest.run() })
