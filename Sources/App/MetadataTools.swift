// MetadataTools.swift (alpha.97, user)
// Metadata > Adjust Camera Dates and Times and Metadata > Delete Metadata, after Photo Mechanic's tools.
// The windows here; the logic is Core/MetaTools.swift and the writing FileOperations.adjustCaptureTimes /
// deleteMetadata (new version beside, read back, picture checked, swapped in), on the one metadata queue.

import AppKit

extension BrowserPane {
    /// The selected pictures for a Metadata tool, or nil (after a beep and a word in the status line).
    private func metadataToolPictures(_ what: String) -> [String]? {
        guard ftpBrowser == nil, !ArchiveCatalog.isArchive(currentPath) else { NSSound.beep(); return nil }
        let pics = selectedPictures.filter { !ArchiveCatalog.isArchive($0.path) }.map { $0.path }
        if pics.isEmpty {
            NSSound.beep()
            photoBar.status.stringValue = "Select the pictures \(what) first"
            return nil
        }
        guard App.ops.metadataTool != nil else {
            showMessage("ExifTool is not available", "Metadata is written with the ExifTool inside PhotoLab.app, which could not be started (Help > Run Photo Metadata Self-Test shows why). Nothing was written.")
            return nil
        }
        return pics
    }

    /// Metadata > Adjust Camera Dates and Times (Photo Mechanic's tool): move the capture time of the
    /// selected pictures by an offset, or to a time worked out from one of them, or set them all to one time.
    @objc func adjustCaptureTimes(_ sender: Any?) {
        guard let pics = metadataToolPictures("to adjust") else { return }
        guard let choice = CaptureTimeDialog(pictures: pics).run() else { return }
        let all = metadataFamily(pics)
        let what: String
        switch choice.adjust {
        case .shift(let n): what = CaptureTimes.describe(n)
        case .setAll(let t): what = "all to " + CaptureTimeDialog.display(t)
        }
        App.log.info("ADJUST TIMES \(what): \(all.count) picture(s)\(choice.setCreated ? ", creation dates too" : "")")
        runMetadataTool("Adjust Camera Dates and Times", images: all) { progress, cancelled in
            App.ops.adjustCaptureTimes(all, choice.adjust, setCreationDate: choice.setCreated, progress: progress, isCancelled: cancelled)
        }
    }

    /// Metadata > Delete Metadata (Photo Mechanic's tool): Exif, IPTC, XMP (inside and the RAW's sidecar),
    /// TIFF fields and the ICC profile, as ticked, taken out of the selected pictures.
    @objc func deleteMetadata(_ sender: Any?) {
        guard let pics = metadataToolPictures("to delete metadata from") else { return }
        let all = metadataFamily(pics)
        let titles = ["Exif", "IPTC", "XMP (Embedded and Sidecar)", "TIFF Fields (Image Description, Artist)", "ICC Profile"]
        let defaults = StripChoice()
        let on = [defaults.exif, defaults.iptc, defaults.xmp, defaults.tiff, defaults.icc]
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        var boxes: [NSButton] = []
        for (t, o) in zip(titles, on) {
            let b = NSButton(checkboxWithTitle: t, target: nil, action: nil)
            b.state = o ? .on : .off
            boxes.append(b)
            stack.addArrangedSubview(b)
        }
        let note = NSTextField(labelWithString: "Exif metadata cannot be deleted from RAW files.")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = ThemeManager.shared.secondaryText
        stack.addArrangedSubview(note)
        stack.frame = NSRect(x: 0, y: 0, width: 420, height: 150)
        let a = ThemedAlert()
        a.alertStyle = .critical
        a.messageText = "Delete Metadata from \(all.count) Picture\(all.count == 1 ? "" : "s")"
        a.informativeText = "The ticked kinds of metadata are taken out of the selected pictures. This cannot be undone (XMP sidecars go to the Trash). Written as Settings > Contact Sheet say for metadata: RAW files only when RAW metadata is written inside them, each new version checked as the write mode asks before it replaces the original. The pictures themselves are not changed."
        a.accessoryView = stack
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var c = StripChoice()
        (c.exif, c.iptc, c.xmp, c.tiff, c.icc) = (boxes[0].state == .on, boxes[1].state == .on, boxes[2].state == .on,
                                                  boxes[3].state == .on, boxes[4].state == .on)
        if c.isEmpty { NSSound.beep(); return }
        let choice = c
        // XMP sidecars go to the Trash: that is a delete for Lockdown.
        if choice.xmp && all.contains(where: { PhotoFormats.isRaw($0) })   /* alpha.131: a DNG may own a sidecar */ && Lockdown.refuses(.delete) { return }
        App.log.info("DELETE METADATA exif \(choice.exif) iptc \(choice.iptc) xmp \(choice.xmp) tiff \(choice.tiff) icc \(choice.icc): \(all.count) picture(s)")
        runMetadataTool("Delete Metadata", images: all) { progress, cancelled in
            let r = App.ops.deleteMetadata(all, choice, progress: progress, isCancelled: cancelled)
            // Without Exif or XMP a picture may be shown another way up: its saved thumbnails are made again.
            if choice.exif || choice.xmp {
                for d in r.done where !PhotoFormats.isSidecar(d.to) { FileOperations.pictureTurned?(d.from) }
            }
            return r
        }
    }

    /// A Metadata tool's write on the one metadata queue (never at the same time as another write), with
    /// the small progress sheet and the pictures' "writing" ring; then Undo, the pictures read again in
    /// every pane, and a report when something was skipped, failed or needs a word.
    private func runMetadataTool(_ title: String, images: [String],
                                 work: @escaping (@escaping (Int, Int) -> Void, @escaping () -> Bool) -> BatchReport) {
        let qp = QuickProgress(title: title, total: images.count, parent: view.window)
        qp.show()
        MetaPending.shared.add(images)
        let started = Date()
        BackgroundMetaWriter.shared.queue.async { [weak self] in
            let r = work({ n, t in qp.set(done: n, total: t) }, { qp.isCancelled })
            DispatchQueue.main.async {
                qp.close()
                MetaPending.shared.remove(images)
                App.log.info(String(format: "\(title): \(r.done.count) file(s) written and checked in %.1f s", Date().timeIntervalSince(started)))
                for n in r.skipped { App.log.info("Skipped: " + n) }
                for n in r.notes { App.log.info("Note: " + n) }
                FilesWritten.post(r, asked: images)
                guard let s = self else { return }
                s.metadataWritten(r, title: title, registerUndo: true, done: { r in
                    let shown = !r.failed.isEmpty || r.notes.contains { $0.contains("hidden") || $0.contains("could not") }
                    if !shown && (!r.skipped.isEmpty || !r.notes.isEmpty) {
                        s.showNotice(title, r.dialogSummary)   // alpha.122 (user): no dialog for what finished
                    }
                })
            }
        }
    }
}

/// Photo Mechanic's Adjust Capture Dates and Times window: the selected pictures one at a time (arrows)
/// with their camera time; Adjust Relative (days, hours, minutes, seconds, + or -) or Adjust Absolute
/// (the right date and time of the picture shown: the difference is applied to every picture, or with
/// "use the adjusted time for all" every picture gets that time); the file creation date optionally.
final class CaptureTimeDialog: NSObject, NSTextFieldDelegate {
    struct Choice {
        let adjust: CaptureAdjust
        let setCreated: Bool
    }

    private let pictures: [String]
    private var index = 0
    private var generation = 0
    /// What was read per picture (main thread): its camera time (nil = none) and thumbnail.
    private var originals: [Int: CaptureStamp?] = [:]
    private var thumbs: [Int: NSImage] = [:]
    private var touchedPicker = false

    private let container = CaptureFlippedView(frame: NSRect(x: 0, y: 0, width: 640, height: 340))
    private let imageView = NSImageView()
    private let counter = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let prevButton = NSButton(title: "\u{25C0}", target: nil, action: nil)
    private let nextButton = NSButton(title: "\u{25B6}", target: nil, action: nil)
    private let originalValue = NSTextField(labelWithString: "")
    private let adjustedValue = NSTextField(labelWithString: "")
    private let relativeRadio = NSButton(radioButtonWithTitle: "Adjust Relative: move every picture by", target: nil, action: nil)
    private let absoluteRadio = NSButton(radioButtonWithTitle: "Adjust Absolute: the right date and time of the picture shown", target: nil, action: nil)
    private let fields = (0..<4).map { _ in NSTextField(string: "0") }
    private let picker = NSDatePicker()
    private let allCheck = NSButton(checkboxWithTitle: "Use the adjusted time for all selected pictures", target: nil, action: nil)
    private let createdCheck = NSButton(checkboxWithTitle: "Also set the files\u{2019} creation date to the adjusted time", target: nil, action: nil)
    private var adjustButton: NSButton?

    init(pictures: [String]) {
        self.pictures = pictures
        super.init()
        build()
    }

    static func display(_ s: CaptureStamp) -> String {
        var t = ""
        if s.hasDate { t += String(format: "%04d-%02d-%02d", s.year, s.month, s.day) }
        if s.hasTime { t += (t.isEmpty ? "" : "  ") + String(format: "%02d:%02d:%02d", s.hour, s.minute, s.second) }
        return t
    }

    private static var utc: TimeZone { return TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? TimeZone.current }

    private func build() {
        let tm = ThemeManager.shared
        func label(_ s: String, _ f: NSRect, bold: Bool = false, small: Bool = false) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.frame = f
            l.font = bold ? NSFont.boldSystemFont(ofSize: 13) : NSFont.systemFont(ofSize: small ? 11 : 13)
            l.textColor = small ? tm.secondaryText : tm.text
            container.addSubview(l)
            return l
        }
        imageView.frame = NSRect(x: 0, y: 0, width: 220, height: 160)
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageFrameStyle = .grayBezel
        container.addSubview(imageView)
        prevButton.frame = NSRect(x: 0, y: 166, width: 34, height: 24)
        nextButton.frame = NSRect(x: 186, y: 166, width: 34, height: 24)
        for (b, sel) in [(prevButton, #selector(previous(_:))), (nextButton, #selector(next(_:)))] {
            b.bezelStyle = .rounded
            b.target = self
            b.action = sel
            container.addSubview(b)
        }
        counter.frame = NSRect(x: 38, y: 169, width: 144, height: 18)
        counter.alignment = .center
        counter.textColor = tm.secondaryText
        container.addSubview(counter)
        nameLabel.frame = NSRect(x: 0, y: 194, width: 220, height: 18)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.font = NSFont.systemFont(ofSize: 11)
        nameLabel.textColor = tm.text
        container.addSubview(nameLabel)

        let x = CGFloat(240)
        _ = label("Original:", NSRect(x: x, y: 0, width: 80, height: 18))
        originalValue.frame = NSRect(x: x + 84, y: 0, width: 316, height: 18)
        originalValue.textColor = tm.text
        container.addSubview(originalValue)
        _ = label("Adjusted:", NSRect(x: x, y: 24, width: 80, height: 18), bold: true)
        adjustedValue.frame = NSRect(x: x + 84, y: 24, width: 316, height: 18)
        adjustedValue.font = NSFont.boldSystemFont(ofSize: 13)
        adjustedValue.textColor = tm.text
        container.addSubview(adjustedValue)

        for r in [relativeRadio, absoluteRadio] {
            r.target = self
            r.action = #selector(modeChanged(_:))
            container.addSubview(r)
        }
        relativeRadio.frame = NSRect(x: x, y: 56, width: 400, height: 20)
        relativeRadio.state = .on
        let names = ["Days", "Hours", "Min", "Sec"]
        for (i, f) in fields.enumerated() {
            let fx = x + 18 + CGFloat(i) * 96
            _ = label(names[i], NSRect(x: fx, y: 84, width: 40, height: 18))
            f.frame = NSRect(x: fx + 40, y: 82, width: 48, height: 22)
            f.alignment = .right
            f.delegate = self
            container.addSubview(f)
        }
        _ = label("Negative numbers move the pictures earlier (-3 hours: from Eastern to Pacific time).", NSRect(x: x + 18, y: 108, width: 382, height: 16), small: true)

        absoluteRadio.frame = NSRect(x: x, y: 138, width: 400, height: 20)
        picker.frame = NSRect(x: x + 18, y: 164, width: 200, height: 24)
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = CaptureTimeDialog.utc
        picker.calendar = cal
        picker.timeZone = CaptureTimeDialog.utc
        picker.target = self
        picker.action = #selector(pickerChanged(_:))
        container.addSubview(picker)
        allCheck.frame = NSRect(x: x + 18, y: 194, width: 382, height: 20)
        allCheck.target = self
        allCheck.action = #selector(settingChanged(_:))
        container.addSubview(allCheck)

        createdCheck.frame = NSRect(x: 0, y: 236, width: 640, height: 20)
        createdCheck.target = self
        createdCheck.action = #selector(settingChanged(_:))
        container.addSubview(createdCheck)
        let note = NSTextField(wrappingLabelWithString: "Changed: the camera date and time fields each picture has - Exif Date/Time Original and Digitized, their XMP twins and the IPTC dates - where Settings > Contact Sheet say metadata is written (in place or a checked new version, as set there). A RAW file is changed only when RAW metadata is written inside it; otherwise its sidecar holds the new time (added there if missing). Edit > Undo puts the old times back.")
        note.frame = NSRect(x: 0, y: 266, width: 640, height: 70)
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = tm.secondaryText
        container.addSubview(note)
    }

    /// Shows the window and waits; nil = cancelled.
    func run() -> Choice? {
        let a = ThemedAlert()
        a.alertStyle = .informational
        a.messageText = "Adjust Camera Dates and Times of \(pictures.count) Picture\(pictures.count == 1 ? "" : "s")"
        a.accessoryView = container
        adjustButton = a.addButton(withTitle: "Adjust")
        a.addButton(withTitle: "Cancel")
        show(0)
        updateControls()
        let r = a.runModal()
        generation += 1          // late reads are dropped
        guard r == .alertFirstButtonReturn, let adj = currentAdjust() else { return nil }
        return Choice(adjust: adj, setCreated: createdCheck.state == .on)
    }

    private func show(_ i: Int) {
        index = max(0, min(pictures.count - 1, i))
        touchedPicker = false
        let path = pictures[index]
        counter.stringValue = "\(index + 1) of \(pictures.count)"
        nameLabel.stringValue = Paths.lastComponent(path)
        prevButton.isEnabled = index > 0
        nextButton.isEnabled = index < pictures.count - 1
        imageView.image = thumbs[index]
        if originals[index] != nil {
            pictureRead()
            return
        }
        originalValue.stringValue = "reading\u{2026}"
        adjustedValue.stringValue = ""
        generation += 1
        let gen = generation, at = index
        // One picture, read only when shown (its camera time; a RAW's sidecar if the RAW has none).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var stamp: CaptureStamp? = nil
            if let tool = App.ops.metadataTool {
                let files = FileOperations.captureFiles([path]).map { $0.file }
                let recs = tool.read(CaptureTimes.readArgs, files: files)
                for f in files { if let s = CaptureTimes.original(recs[f] ?? [:]) { stamp = s; break } }
            }
            let cg = ImageMeta.thumbnail(path: path, maxPixels: 440)
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.originals[at] = .some(stamp)
                if let c = cg { s.thumbs[at] = NSImage(cgImage: c, size: .zero) }
                if gen == s.generation && at == s.index {
                    s.imageView.image = s.thumbs[at]
                    s.pictureRead()
                }
            }
        }
    }

    private var original: CaptureStamp? { return originals[index] ?? nil }

    private func pictureRead() {
        if let o = original {
            originalValue.stringValue = CaptureTimeDialog.display(o)
            if !touchedPicker, let t = o.clockSeconds { picker.dateValue = Date(timeIntervalSince1970: Double(t)) }
        } else {
            originalValue.stringValue = "no camera date or time"
        }
        updateControls()
    }

    private var picked: CaptureStamp {
        return CaptureStamp.fromClock(Int(floor(picker.dateValue.timeIntervalSince1970)))
    }

    private func currentAdjust() -> CaptureAdjust? {
        if relativeRadio.state == .on {
            // What is typed now (a field being edited too); anything not a whole number counts as 0.
            let v = fields.map { f -> Int in
                let t = (f.currentEditor()?.string ?? f.stringValue).trimmingCharacters(in: .whitespaces)
                return max(-99999, min(99999, Int(t.hasPrefix("+") ? String(t.dropFirst()) : t) ?? 0))
            }
            let n = CaptureTimes.seconds(days: v[0], hours: v[1], minutes: v[2], seconds: v[3])
            return n == 0 ? nil : .shift(n)
        }
        if allCheck.state == .on { return .setAll(picked) }
        guard let a = original?.clockSeconds, let b = picked.clockSeconds, a != b else { return nil }
        return .shift(b - a)
    }

    private func updateControls() {
        let rel = relativeRadio.state == .on
        absoluteRadio.state = rel ? .off : .on
        for f in fields { f.isEnabled = rel }
        // Absolute needs the picture's own time, unless every picture gets the time typed.
        picker.isEnabled = !rel
        allCheck.isEnabled = !rel
        let adj = currentAdjust()
        adjustButton?.isEnabled = adj != nil
        guard let o = original else {
            adjustedValue.stringValue = adj.map { a -> String in
                if case .setAll(let t) = a { return CaptureTimeDialog.display(t) }
                if case .shift(let n) = a { return CaptureTimes.describe(n) }
                return ""
            } ?? (rel ? "" : "pick a picture with a camera time")
            return
        }
        guard let a = adj else {
            adjustedValue.stringValue = CaptureTimeDialog.display(o) + "  (no change)"
            return
        }
        switch a {
        case .shift(let n): adjustedValue.stringValue = CaptureTimeDialog.display(o.shifted(by: n)) + "  (" + CaptureTimes.describe(n) + ")"
        case .setAll(let t): adjustedValue.stringValue = CaptureTimeDialog.display(o.set(to: t)) + "  (every picture)"
        }
    }

    @objc private func previous(_ sender: Any?) { show(index - 1) }
    @objc private func next(_ sender: Any?) { show(index + 1) }
    @objc private func modeChanged(_ sender: NSButton) {
        relativeRadio.state = sender === relativeRadio ? .on : .off
        updateControls()
    }
    @objc private func pickerChanged(_ sender: Any?) {
        touchedPicker = true
        updateControls()
    }
    @objc private func settingChanged(_ sender: Any?) { updateControls() }

    func controlTextDidChange(_ obj: Notification) { updateControls() }
}

/// Top-down layout for the window above.
final class CaptureFlippedView: NSView {
    override var isFlipped: Bool { return true }
}
