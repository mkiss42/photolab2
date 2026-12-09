// ElvisMetaWindow.swift
// 1.0.0-alpha.138 (user, Decision Log 2026-12-08): the Elvis Metadata window - one for the app, following the
// selection of the pane in front when it is in Elvis. Read-only in this release (editing comes with the metadata
// release): every field Elvis has for the asset, grouped by Elvis's categories, with what each field is - written
// into the file by Elvis (*), not editable in Elvis (lock) - and the archived state, because on an archived
// asset the * fields will not be editable (Elvis would fetch the original back from tape to write them).
// Edit Metadata (I) in an Elvis pane opens it.

import AppKit

final class ElvisMetaWindow: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate {
    static var shared: ElvisMetaWindow?

    private weak var pane: BrowserPane?
    private var path: String?
    private var gen = 0
    private let header = NSTextField(wrappingLabelWithString: "")
    private let legend = NSTextField(wrappingLabelWithString: "")
    private let find = NSSearchField()
    private let emptyCheck = NSButton(checkboxWithTitle: "Show empty fields", target: nil, action: nil)
    private let textView = NSTextView()
    private var record: [String: Any] = [:]

    static func show(for pane: BrowserPane) {
        let w = shared ?? ElvisMetaWindow()
        shared = w
        w.pane = pane
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.load()
    }

    /// The pane in front changed its selection (or is now the one in front).
    static func selectionChanged(in pane: BrowserPane) {
        guard let w = shared, w.window?.isVisible == true else { return }
        guard ElvisCatalog.isElvis(pane.currentPath), pane.window?.isMainWindow == true || w.pane === pane else { return }
        w.pane = pane
        w.load()
    }

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 720),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        win.title = "Elvis Metadata"
        win.minSize = NSSize(width: 380, height: 300)
        win.setFrameAutosaveName("ElvisMetadataWindow")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        build()
        if win.frame.origin == .zero { win.center() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let content = window?.contentView else { return }
        header.font = NSFont.boldSystemFont(ofSize: 13)
        header.isSelectable = true
        legend.font = NSFont.systemFont(ofSize: 11)
        legend.textColor = .secondaryLabelColor
        legend.stringValue = "Read-only for now. * Elvis also writes the field into the file itself  \u{00B7}  \u{1F512} not editable in Elvis"
        find.placeholderString = "Find a field or value"
        find.delegate = self
        find.target = self
        find.action = #selector(redraw(_:))
        find.sendsSearchStringImmediately = true
        emptyCheck.target = self
        emptyCheck.action = #selector(redraw(_:))
        emptyCheck.state = UserDefaults.standard.bool(forKey: "elvis.meta.showEmpty") ? .on : .off
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = textView
        let bar = NSStackView(views: [find, emptyCheck])
        bar.orientation = .horizontal
        bar.spacing = 10
        for v in [header, legend, bar, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            legend.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            legend.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            legend.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            bar.topAnchor.constraint(equalTo: legend.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor),
            find.widthAnchor.constraint(equalToConstant: 240),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
    }

    func controlTextDidChange(_ obj: Notification) { redraw(nil) }

    /// The selection's first Elvis asset, read in the background (Elvis remembers the last 400).
    private func load() {
        gen += 1
        let my = gen
        guard let p = pane else { show(nil, note: "No window"); return }
        let sel = p.list.selectedRowEntries().filter { ElvisCatalog.isElvis($0.path) && ElvisCatalog.shared.ref($0.path).map { $0.kind == .asset || $0.kind == .collection } == true }
        guard let e = sel.first else {
            path = nil
            show(nil, note: ElvisCatalog.isElvis(p.currentPath) ? "Select an Elvis asset." : "Select an asset in an Elvis pane.")
            return
        }
        path = e.path
        let more = sel.count > 1 ? "  (\(sel.count) selected - showing the first)" : ""
        header.stringValue = e.name + more
        if let m = ElvisCatalog.shared.cachedRecord(e.path) { record = m; redraw(nil); return }
        textView.alphaValue = 0.4
        Elvis.queue.async { [weak self] in
            let got = ElvisCatalog.shared.record(e.path)
            DispatchQueue.main.async {
                guard let s = self, s.gen == my else { return }
                s.textView.alphaValue = 1
                if let m = got.metadata { s.record = m; s.redraw(nil) } else { s.show(nil, note: got.error ?? "Elvis sent nothing for this asset.") }
            }
        }
    }

    private func show(_ text: NSAttributedString?, note: String) {
        record = [:]
        if path == nil { header.stringValue = "Elvis Metadata" }
        textView.textStorage?.setAttributedString(text ?? NSAttributedString(string: note, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
    }

    @objc private func redraw(_ sender: Any?) {
        UserDefaults.standard.set(emptyCheck.state == .on, forKey: "elvis.meta.showEmpty")
        guard let p = path, let r = ElvisCatalog.shared.ref(p) else { return }
        let rows = ElvisCatalog.metaRows(record, fields: ElvisCatalog.shared.fields, showEmpty: emptyCheck.state == .on,
                                        find: find.stringValue)
        let out = NSMutableAttributedString()
        let small = NSFont.systemFont(ofSize: 11)
        let bold = NSFont.boldSystemFont(ofSize: 12)
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: 190)]
        para.headIndent = 190
        para.paragraphSpacing = 2
        func line(_ s: String, _ attrs: [NSAttributedString.Key: Any]) { out.append(NSAttributedString(string: s + "\n", attributes: attrs)) }
        var top = "Elvis path: \(r.elvisPath)\n"
        if !ElvisCatalog.shared.archivedField.isEmpty {
            top += r.archived ? "\u{1F4FC} Archived (on tape): fields marked * will not be editable until it is restored.\n" : "On disk (not archived).\n"
        }
        if !r.checkedOutBy.isEmpty { top += "\u{1F512} Checked out by \(r.checkedOutBy)\n" }
        line(top, [.font: small, .foregroundColor: NSColor.secondaryLabelColor])
        var current = ""
        for row in rows {
            if row.category != current {
                current = row.category
                line("\n" + (current.isEmpty ? "Other" : current), [.font: bold, .foregroundColor: NSColor.labelColor])
            }
            let mark = (row.fileFields ? "* " : "") + (row.editable ? "" : "\u{1F512} ")
            line(mark + row.name + "\t" + row.value, [.font: small, .foregroundColor: row.value.isEmpty ? NSColor.tertiaryLabelColor : NSColor.labelColor,
                                                       .paragraphStyle: para])
        }
        if rows.isEmpty { line(find.stringValue.isEmpty ? "Elvis has no values for this asset." : "No field matches.", [.font: small, .foregroundColor: NSColor.secondaryLabelColor]) }
        textView.textStorage?.setAttributedString(out)
    }
}
