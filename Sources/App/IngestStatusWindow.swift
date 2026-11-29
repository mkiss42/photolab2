// IngestStatusWindow.swift  (PhotoLab)
// Window > Ingest Status: a floating panel with every ingest running now (progress bar, what it is
// copying, Stop) and the finished ones (what was copied, every problem, whether the card was erased
// or ejected, Open the folder). Finished ingests stay listed between launches until Clear Finished.

import AppKit

final class IngestStatusWindow: NSWindowController, NSWindowDelegate {
    static var shared: IngestStatusWindow?

    private let stack = NSStackView()
    private let empty = NSTextField(labelWithString: "No ingests yet. File > Ingest\u{2026} (Cmd-G) starts one.")
    private var rows: [UUID: JobRow] = [:]
    private var builtHistory = -1

    static func show() {
        let w = shared ?? IngestStatusWindow()
        shared = w
        w.showWindow(nil)
        w.window?.orderFront(nil)
        w.reload()
    }

    init() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        p.title = "Ingest Status"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.minSize = NSSize(width: 360, height: 200)
        super.init(window: p)
        p.delegate = self
        build()
        if !p.setFrameUsingName("PhotoLabIngestStatus") {
            if let sf = NSScreen.main?.visibleFrame {
                p.setFrameOrigin(NSPoint(x: sf.maxX - 480, y: sf.maxY - 440))
            }
        }
        p.setFrameAutosaveName("PhotoLabIngestStatus")
        NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: IngestManager.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let content = window?.contentView else { return }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        let doc = StatusFlipped()
        doc.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        let clear = NSButton(title: "Clear Finished", target: self, action: #selector(clear(_:)))
        clear.bezelStyle = .rounded
        clear.controlSize = .small
        let newB = NSButton(title: "Ingest\u{2026}", target: self, action: #selector(newIngest(_:)))
        newB.bezelStyle = .rounded
        newB.controlSize = .small
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [newB, spacer, clear])
        bar.orientation = .horizontal
        empty.textColor = NSColor.secondaryLabelColor
        for v in [scroll, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
    }

    @objc private func changed(_ n: Notification) {
        guard window?.isVisible == true else { return }
        // A job's progress: only its row changes.
        if let job = n.object as? IngestJob, job.active, let r = rows[job.id] {
            r.update(job)
            return
        }
        reload()
    }

    private func reload() {
        let m = IngestManager.shared
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        rows = [:]
        let activeHeader = header("Running now")
        if !m.jobs.isEmpty { stack.addArrangedSubview(activeHeader) }
        for j in m.jobs {
            let r = JobRow(job: j)
            rows[j.id] = r
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
        }
        if !m.history.isEmpty { stack.addArrangedSubview(header("Finished")) }
        for h in m.history {
            let r = JobRow(record: h)
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
        }
        if m.jobs.isEmpty && m.history.isEmpty { stack.addArrangedSubview(empty) }
    }

    private func header(_ s: String) -> NSTextField {
        let h = NSTextField(labelWithString: s.uppercased())
        h.font = NSFont.boldSystemFont(ofSize: 10)
        h.textColor = NSColor.secondaryLabelColor
        return h
    }

    @objc private func clear(_ sender: Any?) { IngestManager.shared.clearHistory() }
    @objc private func newIngest(_ sender: Any?) { IngestWindow.show() }
}

private final class StatusFlipped: NSView {
    override var isFlipped: Bool { return true }
}

/// One ingest: a running job or a finished one.
private final class JobRow: NSStackView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let notes = NSTextField(wrappingLabelWithString: "")
    private let bar = NSProgressIndicator()
    private var jobID: UUID?
    private var folder = ""

    private func setup() {
        orientation = .vertical
        alignment = .leading
        spacing = 3
        title.font = NSFont.boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingMiddle
        detail.font = NSFont.systemFont(ofSize: 11)
        notes.font = NSFont.systemFont(ofSize: 10)
        notes.textColor = NSColor.secondaryLabelColor
        for l in [title, detail, notes] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.controlSize = .small
    }

    private func buttons(_ b: [NSButton]) -> NSStackView {
        for x in b { x.bezelStyle = .rounded; x.controlSize = .small; x.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize) }
        let s = NSStackView(views: b)
        s.orientation = .horizontal
        s.spacing = 6
        return s
    }

    init(job: IngestJob) {
        super.init(frame: .zero)
        setup()
        jobID = job.id
        let stop = NSButton(title: "Stop", target: self, action: #selector(stop(_:)))
        stop.toolTip = "Stops after the file being copied. What was copied stays (checked); the card is not erased."
        for v in [title, bar, detail, notes, buttons([stop])] as [NSView] { addArrangedSubview(v) }
        bar.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        update(job)
    }

    init(record: IngestRecord) {
        super.init(frame: .zero)
        setup()
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        title.stringValue = (record.ok ? "\u{2713} " : "\u{26A0} ") + record.title + "   " + f.string(from: record.date)
        detail.stringValue = record.detail
        detail.textColor = record.ok ? NSColor.labelColor : NSColor.systemRed
        notes.stringValue = record.notes.suffix(12).joined(separator: "\n")
        folder = record.folder
        var v: [NSView] = [title, detail]
        if !record.notes.isEmpty { v.append(notes) }
        if !folder.isEmpty {
            let open = NSButton(title: "Open the Folder", target: self, action: #selector(openFolder(_:)))
            v.append(buttons([open]))
        }
        for x in v { addArrangedSubview(x) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ job: IngestJob) {
        title.stringValue = job.title
        bar.doubleValue = job.progress
        detail.stringValue = job.detail
        let problems = job.notes.filter { $0.hasPrefix("NOT DONE") || $0.contains("taken") }
        notes.stringValue = problems.suffix(6).joined(separator: "\n")
        notes.isHidden = problems.isEmpty
    }

    @objc private func stop(_ sender: Any?) {
        if let id = jobID { IngestManager.shared.stop(id) }
    }

    @objc private func openFolder(_ sender: Any?) {
        guard !folder.isEmpty, let app = NSApp.delegate as? AppDelegate else { return }
        _ = app.newWindow(path: folder)   // never checked here: the folder may be on a share
    }
}
