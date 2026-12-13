// ScrollingTextField.swift
// alpha.165 (user): the tall fields of Edit Metadata and the Metadata Template (stationery) - caption, keywords,
// persons shown - scroll when their text runs past the bottom. The field stays an NSTextField (every caller,
// delegate and Return handling is unchanged); it grows with its text inside a fixed-height scroll view, and
// the caret is kept in sight while typing.

import AppKit

final class ScrollingTextField: NSTextField {
    /// The visible height (the scroll view's); the field is never shorter.
    var minHeight: CGFloat = 44

    override var stringValue: String {
        didSet { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
        guard let c = cell?.copy() as? NSCell else { return super.intrinsicContentSize }
        if let ed = currentEditor() { c.stringValue = ed.string }
        let w = bounds.width > 20 ? bounds.width : 330
        let h = c.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 100_000)).height
        return NSSize(width: NSView.noIntrinsicMetric, height: max(minHeight, ceil(h) + 4))
    }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        invalidateIntrinsicContentSize()
        // After the new height is laid out: the line with the caret in sight.
        DispatchQueue.main.async { [weak self] in
            guard let s = self, let tv = s.currentEditor() as? NSTextView else { return }
            s.superview?.superview?.layoutSubtreeIfNeeded()
            tv.scrollRangeToVisible(tv.selectedRange())
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
    }

    /// The field inside its scroll view, `width` x `height` on screen.
    func embedded(width: CGFloat, height: CGFloat) -> NSScrollView {
        minHeight = height
        usesSingleLineMode = false
        cell?.wraps = true
        cell?.isScrollable = false
        lineBreakMode = .byWordWrapping
        let sv = BaselineScrollView()
        sv.field = self
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.borderType = .noBorder
        sv.drawsBackground = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(self)
        sv.documentView = doc
        let clip = sv.contentView
        NSLayoutConstraint.activate([
            sv.widthAnchor.constraint(equalToConstant: width),
            sv.heightAnchor.constraint(equalToConstant: height),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            topAnchor.constraint(equalTo: doc.topAnchor),
            leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        return sv
    }
}

/// Lines its label up with the field's first line in a baseline-aligned row.
final class BaselineScrollView: NSScrollView {
    weak var field: NSTextField?
    override var firstBaselineOffsetFromTop: CGFloat {
        return field?.firstBaselineOffsetFromTop ?? super.firstBaselineOffsetFromTop
    }
    override var lastBaselineOffsetFromBottom: CGFloat {
        return field.map { frame.height - $0.firstBaselineOffsetFromTop } ?? super.lastBaselineOffsetFromBottom
    }
}
