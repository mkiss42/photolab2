// IBSpell.swift - InstaBinder alpha.115 (user): a simple spelling checker for the captions, American English,
// with macOS's own spelling checker (NSSpellChecker). It goes through the global caption, then each page's own
// global caption and custom caption (variables such as {filename} are skipped). For each misspelled word:
// type the replacement (or pick a suggestion) and press Return, or Ignore, Ignore All (this round only), Learn
// (kept: InstaBinder's own list, managed with Learned Words...). Return on an unchanged word goes on to the next.
// At the end: "All words were checked. Starting from the beginning."; with nothing left: "All Clear".

import AppKit

struct IBSpellField {
    enum Kind { case global, override, custom, numbered, shot }
    let page: String?
    let kind: Kind
    var text: String
    let place: String
    var index = 0                  // .numbered: which custom caption (0 = custom caption 1)
    var key = ""                   // .shot: the picture whose caption it is

    init(page: String?, kind: Kind, text: String, place: String, index: Int = 0, key: String = "") {
        self.page = page; self.kind = kind; self.text = text; self.place = place; self.index = index; self.key = key
    }
}

final class IBSpellWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = IBSpellWindow()

    private weak var host: IBWindowController?
    private var window: NSPanel?
    private var fields: [IBSpellField] = []
    private var fi = 0
    private var range = NSRange(location: NSNotFound, length: 0)
    private var word = ""
    private var tag = 0
    private var sessionIgnored = Set<String>()
    private let checker = NSSpellChecker.shared
    private var lang: String? { return IBSpellWindow.language }

    static var language: String? {
        let a = NSSpellChecker.shared.availableLanguages
        return a.contains("en_US") ? "en_US" : (a.contains("en") ? "en" : nil)
    }

    /// alpha.117 (preflight): the misspelled words of `text` (variables skipped; learned words are not misspelled).
    static func misspelled(_ text: String) -> [String] {
        let ch = NSSpellChecker.shared
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { ch.closeSpellDocument(withTag: tag) }
        ch.setIgnoredWords(IBStore.shared.learnedWords, inSpellDocumentWithTag: tag)
        let masked = IBSpellText.masked(text) as NSString
        var out: [String] = []
        var at = 0
        while at < masked.length {
            let r = ch.checkSpelling(of: masked as String, startingAt: at, language: language, wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
            if r.location == NSNotFound || r.length == 0 || r.location < at { break }
            out.append(masked.substring(with: r))
            at = r.location + r.length
        }
        return out
    }

    private let place = NSTextField(labelWithString: "")
    private let context = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 70))
    private let replaceField = NSTextField(string: "")
    private let suggestions = NSPopUpButton(frame: .zero, pullsDown: true)
    private let status = NSTextField(labelWithString: "")
    private var actionButtons: [NSButton] = []

    // Learned words
    private var learnedWindow: NSPanel?
    private let learnedTable = NSTableView()

    func open(_ h: IBWindowController) {
        host = h
        if window == nil { build() }
        if tag != 0 { checker.closeSpellDocument(withTag: tag) }
        tag = NSSpellChecker.uniqueSpellDocumentTag()
        sessionIgnored = []
        applyIgnored()
        fields = h.spellFields()
        fi = 0
        range = NSRange(location: NSNotFound, length: 0)
        window?.makeKeyAndOrderFront(nil)
        advance(fromStart: true)
    }

    private func build() {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 300), styleMask: [.titled, .closable, .utilityWindow],
                        backing: .buffered, defer: false)
        w.title = "Spelling"
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.delegate = self
        let c = w.contentView!
        place.frame = NSRect(x: 16, y: 268, width: 508, height: 18)
        place.font = NSFont.boldSystemFont(ofSize: 12)
        place.lineBreakMode = .byTruncatingTail
        let sv = NSScrollView(frame: NSRect(x: 16, y: 180, width: 508, height: 80))
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        context.isEditable = false
        context.isSelectable = true
        context.textContainerInset = NSSize(width: 4, height: 4)
        context.autoresizingMask = [.width]
        sv.documentView = context
        let rl = NSTextField(labelWithString: "Change to")
        rl.frame = NSRect(x: 16, y: 146, width: 70, height: 18)
        replaceField.frame = NSRect(x: 90, y: 142, width: 260, height: 24)
        suggestions.frame = NSRect(x: 356, y: 140, width: 168, height: 28)
        suggestions.addItem(withTitle: "Suggestions")
        let replaceB = button("Change", #selector(replaceWord(_:)), at: NSRect(x: 16, y: 98, width: 100, height: 30))
        replaceB.keyEquivalent = "\r"
        replaceB.toolTip = "Return: changes the word to what is typed; if it is unchanged, goes on to the next word"
        let ignoreB = button("Ignore", #selector(ignoreWord(_:)), at: NSRect(x: 120, y: 98, width: 90, height: 30))
        let ignoreAllB = button("Ignore All", #selector(ignoreAll(_:)), at: NSRect(x: 214, y: 98, width: 96, height: 30))
        ignoreAllB.toolTip = "Ignores this word everywhere, for this round of checking"
        let learnB = button("Learn", #selector(learnWord(_:)), at: NSRect(x: 314, y: 98, width: 90, height: 30))
        learnB.toolTip = "Never marks this word again (Learned Words... to manage the list)"
        let prevB = button("\u{25C0}", #selector(prevWord(_:)), at: NSRect(x: 420, y: 98, width: 50, height: 30))
        let nextB = button("\u{25B6}", #selector(nextWord(_:)), at: NSRect(x: 474, y: 98, width: 50, height: 30))
        prevB.toolTip = "Previous misspelled word"
        nextB.toolTip = "Next misspelled word"
        actionButtons = [replaceB, ignoreB, ignoreAllB, learnB]
        let learnedB = button("Learned Words\u{2026}", #selector(showLearned(_:)), at: NSRect(x: 16, y: 14, width: 150, height: 30))
        let closeB = button("Close", #selector(closeWindow(_:)), at: NSRect(x: 424, y: 14, width: 100, height: 30))
        closeB.keyEquivalent = "\u{1b}"
        status.frame = NSRect(x: 16, y: 62, width: 508, height: 22)
        status.font = NSFont.boldSystemFont(ofSize: 14)
        for v in [place, sv, rl, replaceField, suggestions, replaceB, ignoreB, ignoreAllB, learnB, prevB, nextB, learnedB, closeB, status] as [NSView] { c.addSubview(v) }
        w.center()
        window = w
    }

    private func button(_ t: String, _ a: Selector, at r: NSRect) -> NSButton {
        let b = NSButton(title: t, target: self, action: a)
        b.bezelStyle = .rounded
        b.frame = r
        return b
    }

    private func applyIgnored() {
        checker.setIgnoredWords(Array(Set(IBStore.shared.learnedWords).union(sessionIgnored)), inSpellDocumentWithTag: tag)
    }

    // MARK: Finding words

    /// The next misspelled word at or after (field, offset), or nil.
    private func find(field start: Int, offset: Int) -> (Int, NSRange)? {
        var i = max(0, start)
        while i < fields.count {
            let masked = IBSpellText.masked(fields[i].text)
            let from = i == start ? offset : 0
            if from <= (masked as NSString).length {
                let r = checker.checkSpelling(of: masked, startingAt: from, language: lang, wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
                if r.location != NSNotFound && r.length > 0 { return (i, r) }
            }
            i += 1
        }
        return nil
    }

    private func refreshFields() {
        if let h = host { fields = h.spellFields() }
        if fi >= fields.count { fi = max(0, fields.count - 1) }
    }

    /// On to the next word from where the last one was (or from the start).
    private func advance(fromStart: Bool = false, from offset: Int? = nil) {
        refreshFields()
        let startField = fromStart ? 0 : fi
        let startOffset = fromStart ? 0 : (offset ?? (range.location == NSNotFound ? 0 : range.location + range.length))
        if let (i, r) = find(field: startField, offset: startOffset) { host?.spellPassed(fields, upTo: i); show(i, r); return }
        host?.spellPassed(fields, upTo: fields.count)        // every caption checked: the pages are clean (alpha.117)
        if fromStart || find(field: 0, offset: 0) == nil { allClear(); return }
        let a = PluginAlert()
        a.messageText = "All words were checked. Starting from the beginning."
        a.runModal()
        if let (i, r) = find(field: 0, offset: 0) { show(i, r) } else { allClear() }
    }

    private func show(_ i: Int, _ r: NSRange) {
        fi = i
        range = r
        let text = fields[i].text
        word = (text as NSString).substring(with: r)
        place.stringValue = fields[i].place
        let at = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        at.addAttributes([.foregroundColor: NSColor.systemRed, .font: NSFont.boldSystemFont(ofSize: 13),
                          .underlineStyle: NSUnderlineStyle.single.rawValue], range: r)
        context.textStorage?.setAttributedString(at)
        context.scrollRangeToVisible(r)
        let guesses = checker.guesses(forWordRange: r, in: IBSpellText.masked(text), language: lang, inSpellDocumentWithTag: tag) ?? []
        suggestions.removeAllItems()
        suggestions.addItem(withTitle: guesses.isEmpty ? "No suggestions" : "Suggestions")
        for g in guesses.prefix(12) {
            let it = NSMenuItem(title: g, action: #selector(pickSuggestion(_:)), keyEquivalent: "")
            it.target = self
            suggestions.menu?.addItem(it)
        }
        replaceField.stringValue = guesses.first ?? word
        status.stringValue = ""
        for b in actionButtons { b.isEnabled = true }
        window?.makeFirstResponder(replaceField)
        replaceField.currentEditor()?.selectAll(nil)
        if let h = host { h.spellReveal(fields[i]) }
    }

    private func allClear() {
        range = NSRange(location: NSNotFound, length: 0)
        word = ""
        place.stringValue = fields.isEmpty ? "No captions to check" : "Every caption checked"
        context.textStorage?.setAttributedString(NSAttributedString(string: ""))
        replaceField.stringValue = ""
        suggestions.removeAllItems()
        suggestions.addItem(withTitle: "Suggestions")
        status.stringValue = "All Clear"
        status.textColor = .systemGreen
        for b in actionButtons { b.isEnabled = false }
    }

    // MARK: Actions

    @objc private func pickSuggestion(_ sender: NSMenuItem) { replaceField.stringValue = sender.title }

    @objc private func replaceWord(_ sender: Any?) {
        guard range.location != NSNotFound, fi < fields.count, let h = host else { advance(fromStart: true); return }
        let new = replaceField.stringValue
        if new.isEmpty || new == word { ignoreWord(nil); return }
        if h.spellReplace(fields[fi], range: range, with: new) != nil {
            advance(from: range.location + (new as NSString).length)
        } else {
            ignoreWord(nil)
        }
    }

    @objc private func ignoreWord(_ sender: Any?) { advance() }

    @objc private func ignoreAll(_ sender: Any?) {
        if !word.isEmpty { sessionIgnored.insert(word); applyIgnored() }
        advance(from: range.location == NSNotFound ? 0 : range.location)
    }

    @objc private func learnWord(_ sender: Any?) {
        if !word.isEmpty && !IBStore.shared.learnedWords.contains(word) {
            IBStore.shared.learnedWords.append(word)
            IBStore.shared.learnedWords.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            IBStore.shared.saveSettings()
            applyIgnored()
        }
        advance(from: range.location == NSNotFound ? 0 : range.location)
    }

    @objc private func nextWord(_ sender: Any?) { advance() }

    @objc private func prevWord(_ sender: Any?) {
        refreshFields()
        // every misspelled word before the current one; the last of them
        var last: (Int, NSRange)? = nil
        var i = 0, off = 0
        while let (f, r) = find(field: i, offset: off) {
            if range.location != NSNotFound && (f > fi || (f == fi && r.location >= range.location)) { break }
            last = (f, r)
            i = f
            off = r.location + max(1, r.length)
        }
        if let (f, r) = last { show(f, r) } else { NSSound.beep() }
    }

    @objc private func closeWindow(_ sender: Any?) { window?.close() }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        if tag != 0 { checker.closeSpellDocument(withTag: tag); tag = 0 }
        learnedWindow?.close()
    }

    // MARK: Learned words

    @objc private func showLearned(_ sender: Any?) {
        if learnedWindow == nil {
            let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 340), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
            w.title = "Learned Words"
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            let sv = NSScrollView(frame: NSRect(x: 12, y: 52, width: 276, height: 276))
            sv.hasVerticalScroller = true
            sv.borderType = .bezelBorder
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("w"))
            col.title = "Word"
            col.width = 250
            learnedTable.addTableColumn(col)
            learnedTable.headerView = nil
            learnedTable.allowsMultipleSelection = true
            learnedTable.dataSource = self
            learnedTable.delegate = self
            sv.documentView = learnedTable
            let del = NSButton(title: "Delete", target: self, action: #selector(deleteLearned(_:)))
            del.bezelStyle = .rounded
            del.frame = NSRect(x: 12, y: 10, width: 100, height: 30)
            w.contentView?.addSubview(sv)
            w.contentView?.addSubview(del)
            learnedWindow = w
        }
        learnedTable.reloadData()
        if let lw = learnedWindow, let sw = window {
            lw.setFrameOrigin(NSPoint(x: sw.frame.maxX + 8, y: sw.frame.maxY - lw.frame.height))
        }
        learnedWindow?.makeKeyAndOrderFront(nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return IBStore.shared.learnedWords.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        let w = IBStore.shared.learnedWords
        return row < w.count ? w[row] : nil
    }

    @objc private func deleteLearned(_ sender: Any?) {
        let rows = learnedTable.selectedRowIndexes
        if rows.isEmpty { NSSound.beep(); return }
        IBStore.shared.learnedWords = IBStore.shared.learnedWords.enumerated().filter { !rows.contains($0.offset) }.map { $0.element }
        IBStore.shared.saveSettings()
        applyIgnored()
        learnedTable.reloadData()
    }
}
