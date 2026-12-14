// Tutorial.swift
// alpha.168 (user): PhotoLab's tutorial for new users (Help > PhotoLab Tutorial). Short lessons, each a few steps;
// a speech bubble grows out of the button, file or menu the step is about, and a pulsing outline shows where to
// click. Each step is a small task PhotoLab watches for (the file really renamed, the view really switched): then
// "Nice!" and on to the next. Stuck for a while: a hint. Back, Skip, Pause; progress is kept.
//
// The practice: a made-up folder in the home folder (TutorialPractice). While the tutorial runs, PhotoLab changes
// files only there (FileFence, in FileOperations) and nothing in Elvis (ElvisClient.changesPaused).
// The lessons themselves are in TutorialLessons.swift.

import AppKit
import ApplicationServices
import ImageIO

// MARK: - Lessons and steps

enum TutorialAnchor {
    /// No particular place: the bubble sits over the practice window.
    case none
    case sidebar
    /// The sidebar row of this folder.
    case sidebarPath(String)
    case viewButtons
    case pathBar
    /// The file list / contact sheet of the practice window.
    case files
    /// An item of the folder shown, by name.
    case file(String)
    /// A control in the practice window, by the start of its tooltip.
    case toolTip(String)
    /// A menu in the menu bar, by its title.
    case menu(String)
    case preview
    /// A window by the start of its title (Ingest, Edit Metadata ...).
    case window(String)
    /// A section of the Settings window, by its id.
    case settingsSection(String)
    case settingsPage
}

/// Where a step's bubble would rather be, beside what it points at.
enum TutorialSide { case right, left, below, above }

struct TutorialStep {
    var text: String
    /// alpha.169 (user): the side the bubble goes on when it fits (Settings: left, not over the page).
    var side: TutorialSide? = nil
    var anchor: TutorialAnchor = .none
    /// More explicit instructions, offered after a while (Show me).
    var hint: String? = nil
    /// The task is done. nil = an explanation: the bubble has a Next button.
    var check: (() -> Bool)? = nil
    /// The task may be left out (a Next button too) - e.g. it needs something this Mac may not have.
    var optional = false
    /// Run when the step starts (go to a folder, switch the view ...).
    var prepare: (() -> Void)? = nil

    init(_ text: String, anchor: TutorialAnchor = .none, side: TutorialSide? = nil, hint: String? = nil, optional: Bool = false,
         prepare: (() -> Void)? = nil, check: (() -> Bool)? = nil) {
        self.text = text
        self.side = side
        self.anchor = anchor
        self.hint = hint
        self.optional = optional
        self.prepare = prepare
        self.check = check
    }
}

struct TutorialLesson {
    let id: String
    let title: String
    let minutes: Int
    let blurb: String
    let steps: [TutorialStep]
    /// alpha.169: run when the lesson starts and when it is left (done, another lesson, End, Pause is not
    /// leaving) - a setting changed for the lesson is put back there.
    var onEnter: (() -> Void)? = nil
    var onLeave: (() -> Void)? = nil
}

// MARK: - The manager

final class Tutorial: NSObject {
    static let shared = Tutorial()

    private(set) lazy var lessons: [TutorialLesson] = TutorialLessons.all()
    private(set) var running = false
    private(set) var paused = false
    private var lessonIndex = 0
    private var stepIndex = 0
    private var stepStarted = Date()
    private var succeeded = false
    private var timer: Timer?
    private let bubble = TutorialBubble()
    private let highlight = TutorialHighlight()
    private let pausePill = TutorialPausePill()
    private var listWindow: TutorialListWindow?
    /// The practice window (a browser window opened on the practice share).
    weak var window: BrowserWindowController?
    /// Menu items chosen lately (titles, newest last), for steps that ask to choose one.
    private(set) var chosenMenus: [(title: String, at: Date)] = []
    private var menuObserver: NSObjectProtocol?
    /// The practice folders put in the sidebar for the tutorial (kept, so a quit in between still takes them out).
    private var addedFavorites: [String] {
        get { return UserDefaults.standard.stringArray(forKey: "tutorial.favorites") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "tutorial.favorites") }
    }

    private let d = UserDefaults.standard
    var completed: Set<String> {
        get { return Set(d.stringArray(forKey: "tutorial.completed") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "tutorial.completed") }
    }
    /// Where the last lesson was left ("lessonID/step").
    private var position: String? {
        get { return d.string(forKey: "tutorial.position") }
        set { d.set(newValue, forKey: "tutorial.position") }
    }

    private override init() {
        super.init()
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { [weak self] n in
            guard let s = self, let item = n.userInfo?["MenuItem"] as? NSMenuItem else { return }
            s.chosenMenus.append((item.title, Date()))
            if s.chosenMenus.count > 30 { s.chosenMenus.removeFirst(10) }
        }
        bubble.onNext = { [weak self] in self?.nextTapped() }
        bubble.onBack = { [weak self] in self?.back() }
        bubble.onSkip = { [weak self] in self?.skip() }
        bubble.onPause = { [weak self] in self?.pause() }
        bubble.onHint = { [weak self] in self?.showHint() }
        bubble.onLessons = { [weak self] in self?.pause(); self?.showLessonList(nil) }
        pausePill.onContinue = { [weak self] in self?.resume() }
        bubble.onReplace = { [weak self] in
            guard let s = self, s.running, !s.paused else { return }
            if s.succeeded { s.placeBubbleOnly(over: .none) } else { s.place(animated: true) }
        }
        pausePill.onEnd = { [weak self] in self?.end() }
    }

    /// A menu item with this title was chosen since the step started.
    func chose(_ title: String) -> Bool {
        return chosenMenus.contains { $0.at >= stepStarted && $0.title.hasPrefix(title) }
    }

    // MARK: Lesson list (Help > PhotoLab Tutorial)

    @objc func showLessonList(_ sender: Any?) {
        if listWindow == nil { listWindow = TutorialListWindow() }
        listWindow?.refresh()
        listWindow?.showWindow(nil)
        listWindow?.window?.makeKeyAndOrderFront(nil)
    }

    var resumeTitle: String? {
        guard let p = position, let id = p.split(separator: "/").first, let l = lessons.first(where: { $0.id == String(id) }) else { return nil }
        return l.title
    }

    /// Offered once, to someone new to PhotoLab (AppDelegate at the first launch).
    func offerToNewUser() {
        guard d.object(forKey: "tutorial.offered") == nil else { return }
        d.set(true, forKey: "tutorial.offered")
        let a = ThemedAlert()
        a.messageText = "New to PhotoLab?"
        a.informativeText = "A short tutorial shows you around, with practice files you can't break. About an hour in all, in small lessons - stop whenever you like. It's always in Help > PhotoLab Tutorial."
        a.addButton(withTitle: "Start the Tutorial")
        a.addButton(withTitle: "Not Now")
        if a.runModal() == .alertFirstButtonReturn { start(lesson: 0) }
    }

    func markOffered() { if d.object(forKey: "tutorial.offered") == nil { d.set(true, forKey: "tutorial.offered") } }

    /// At launch: PhotoLab was quit during the tutorial - its sidebar shortcuts go (the fence was in memory only).
    func cleanUpAtLaunch() {
        Tutorial.setsBack()                 // alpha.169: settings changed for a lesson, put back
        if UserDefaults.standard.dictionary(forKey: "tutorial.templateAside") != nil { Tutorial.templateBack() }
        let added = addedFavorites
        guard !added.isEmpty else { return }
        Prefs.favorites = Prefs.favorites.filter { !added.contains($0) }
        addedFavorites = []
    }

    // MARK: Start / end

    func start(lesson i: Int, step: Int = 0) {
        guard i >= 0, i < lessons.count else { return }
        // a lesson done before has changed its files: offer a fresh practice folder, so the steps work as written
        if step == 0 && completed.contains(lessons[i].id) && TutorialPractice.exists {
            let a = ThemedAlert()
            a.messageText = "Start with a fresh practice folder?"
            a.informativeText = "You did this lesson before, so its practice files have changed. A fresh practice folder makes every step work as written (the old one goes to the Trash)."
            a.addButton(withTitle: "Fresh Folder")
            a.addButton(withTitle: "Keep It As It Is")
            if a.runModal() == .alertFirstButtonReturn {
                let wait = TutorialWaitPanel("Making the practice folder again\u{2026}")
                TutorialPractice.reset { [weak self] err in
                    wait.close()
                    if err != nil { Log.shared?.warn("W-TUTORIAL-2 the practice folder could not be made again") }
                    self?.window?.pane.refresh(nil)
                    self?.begin(lesson: i, step: 0)
                }
                return
            }
        }
        begin(lesson: i, step: step)
    }

    /// The lesson whose onEnter ran (its onLeave runs when it is left).
    private var entered: Int?

    private func enter(_ i: Int) {
        if entered == i { return }
        leaveLesson()
        entered = i
        lessons[i].onEnter?()
    }

    private func leaveLesson() {
        guard let i = entered else { return }
        entered = nil
        lessons[i].onLeave?()
    }

    private func begin(lesson i: Int, step: Int) {
        prepareSession { [weak self] ok in
            guard let s = self, ok else { return }
            s.enter(i)
            s.lessonIndex = i
            s.stepIndex = max(0, min(step, s.lessons[i].steps.count - 1))
            s.running = true
            s.paused = false
            s.pausePill.hide()
            s.listWindow?.close()
            Log.shared?.info("TUTORIAL lesson \(s.lessons[i].id) started")
            s.showStep()
        }
    }

    /// Continue where the tutorial was left.
    func continueWhereLeft() {
        if let p = position {
            let parts = p.split(separator: "/").map(String.init)
            if let i = lessons.firstIndex(where: { $0.id == parts.first }) { start(lesson: i, step: parts.count > 1 ? Int(parts[1]) ?? 0 : 0); return }
        }
        start(lesson: lessons.firstIndex { !completed.contains($0.id) } ?? 0)
    }

    /// The practice folder, the fence, the sidebar shortcuts and the practice window - once per session.
    private func prepareSession(_ done: @escaping (Bool) -> Void) {
        let fenceUp = {
            FileFence.shared.set([TutorialPractice.root], own: { p in AppFiles.shared?.isOwned(p) ?? false })
            ElvisClient.changesPaused = "The PhotoLab tutorial is running: nothing is added to or changed in Elvis until you end it (Help > PhotoLab Tutorial). Nothing was changed."
            for p in [TutorialPractice.share, TutorialPractice.card, TutorialPractice.backup] where !Prefs.favorites.contains(p) {
                Prefs.favorites = Prefs.favorites + [p]
                self.addedFavorites.append(p)
            }
            self.ensureWindow()
            done(true)
        }
        if TutorialPractice.exists && TutorialPractice.isCurrent { fenceUp(); return }
        // alpha.169: a practice folder made by an older tutorial goes to the Trash and is made again
        let old = TutorialPractice.exists
        let wait = TutorialWaitPanel(old ? "Making the practice folder new for this version\u{2026}" : "Making the practice folder\u{2026}")
        let make: (@escaping (String?) -> Void) -> Void = old ? TutorialPractice.reset(done:) : TutorialPractice.build(done:)
        make { err in
            wait.close()
            if let e = err {
                let a = ThemedAlert()
                a.messageText = "The practice folder could not be made"
                a.informativeText = e + "\n\nThe tutorial needs it. Nothing else was changed."
                a.addButton(withTitle: "OK")
                a.runModal()
                done(false)
                return
            }
            fenceUp()
        }
    }

    /// The practice window: opened on the practice share when there is none (or it was closed).
    @discardableResult
    func ensureWindow() -> BrowserWindowController? {
        if let w = window, w.window?.isVisible == true { return w }
        guard let app = NSApp.delegate as? AppDelegate else { return nil }
        let c = app.newWindow(path: TutorialPractice.share)
        window = c
        return c
    }

    func pause() {
        guard running else { return }
        paused = true
        stopTimer()
        bubble.hide()
        highlight.hide()
        pausePill.show()
        Log.shared?.info("TUTORIAL paused")
    }

    func resume() {
        guard running else { continueWhereLeft(); return }
        paused = false
        pausePill.hide()
        ensureWindow()
        showStep()
    }

    /// End the tutorial: the fence comes down, the sidebar shortcuts go, everything else stays as it is.
    func end() {
        leaveLesson()
        running = false
        paused = false
        stopTimer()
        bubble.hide()
        highlight.hide()
        pausePill.hide()
        FileFence.shared.set([], own: nil)
        ElvisClient.changesPaused = nil
        if !addedFavorites.isEmpty {
            Prefs.favorites = Prefs.favorites.filter { !addedFavorites.contains($0) }
            addedFavorites = []
        }
        Log.shared?.info("TUTORIAL ended")
    }

    var isOn: Bool { return running }

    // MARK: Steps

    private var lesson: TutorialLesson { return lessons[lessonIndex] }
    private var step: TutorialStep { return lesson.steps[stepIndex] }

    private func showStep() {
        guard running, !paused else { return }
        position = "\(lesson.id)/\(stepIndex)"
        stepStarted = Date()
        succeeded = false
        ensureWindow()
        step.prepare?()
        let s = step
        let head = "\(lessonIndex + 1). \(lesson.title)  \u{00B7}  step \(stepIndex + 1) of \(lesson.steps.count)"
        let needsNext = s.check == nil || s.optional
        bubble.configure(head: head, text: s.text, hint: nil, showNext: needsNext, nextTitle: stepIndex == lesson.steps.count - 1 ? "Finish" : "Next",
                         canBack: stepIndex > 0, offerHint: false)
        bubble.resetPlacement()
        lastTarget = nil
        place(animated: true)
        startTimer()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    private func tick() {
        guard running, !paused, !succeeded else { return }
        // alpha.169 (user): checked first - once done, the bubble stays where it is ("Nice!") until the next step
        if let c = step.check, c() {
            succeeded = true
            highlight.hide()
            bubble.flashSuccess()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.advance() }
            return
        }
        place(animated: false)
        if step.hint != nil && !bubble.hintOffered && Date().timeIntervalSince(stepStarted) > 20 { bubble.offerHint() }
    }

    private func showHint() {
        guard let h = step.hint else { return }
        bubble.showHint(h)
        place(animated: false)
    }

    private func nextTapped() {
        guard running else { return }
        advance()
    }

    private func advance() {
        guard running else { return }
        if stepIndex + 1 < lesson.steps.count {
            stepIndex += 1
            showStep()
            return
        }
        // lesson done
        var c = completed
        c.insert(lesson.id)
        completed = c
        leaveLesson()
        Log.shared?.info("TUTORIAL lesson \(lesson.id) done")
        stopTimer()
        highlight.hide()
        let nextIndex = lessonIndex + 1
        if nextIndex < lessons.count {
            position = "\(lessons[nextIndex].id)/0"
            bubble.configureDone(text: "Lesson done! Next: \(lessons[nextIndex].title) (about \(lessons[nextIndex].minutes) min).",
                                 primary: "Next Lesson", secondary: "Lesson List") { [weak self] primary in
                guard let s = self else { return }
                if primary { s.enter(nextIndex); s.lessonIndex = nextIndex; s.stepIndex = 0; s.showStep() } else { s.pause(); s.showLessonList(nil) }
            }
        } else {
            position = nil
            bubble.configureDone(text: "That's the whole tutorial - well done! You know your way around PhotoLab now. The practice folder stays in your home folder to play with.",
                                 primary: "End Tutorial", secondary: "Lesson List") { [weak self] primary in
                guard let s = self else { return }
                if primary { s.end() } else { s.pause(); s.showLessonList(nil) }
            }
        }
        placeBubbleOnly(over: .none)
    }

    private func back() {
        guard running, stepIndex > 0 else { return }
        stepIndex -= 1
        showStep()
    }

    private func skip() {
        guard running else { return }
        Log.shared?.info("TUTORIAL step skipped")
        advance()
    }

    // MARK: Where things are

    /// What the step points at, as last found (alpha.169: kept when it disappears, so the bubble doesn't jump).
    private var lastTarget: NSRect?

    private func place(animated: Bool) {
        var target = rect(for: step.anchor)
        if case .menu = step.anchor, let r = target {
            target = highlight.showArrow(under: r)      // alpha.169 (user): an arrow, not a box, for the menu bar
        } else if let r = target {
            highlight.show(around: r)
        } else {
            highlight.hide()
        }
        if target == nil { target = lastTarget } else { lastTarget = target }
        bubble.show(pointingAt: target, fallback: fallbackRect(), prefer: step.side, avoid: obstacles(), animated: animated)
    }

    private func placeBubbleOnly(over a: TutorialAnchor) {
        bubble.show(pointingAt: nil, fallback: fallbackRect(), prefer: nil, avoid: obstacles(), animated: true)
    }

    /// alpha.169 (user): windows the bubble must not cover - every window (PhotoLab's dialogs and popovers, a
    /// plugin's windows, any app's) in front of the practice window. Read from the window list (frames only).
    private func obstacles() -> [NSRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
            let screen0 = NSScreen.screens.first else { return [] }
        let practice = window?.window?.windowNumber ?? -1
        let ours = Set(bubble.windowNumbers + [highlight.windowNumber])
        var out: [NSRect] = []
        for w in list {
            let num = (w[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            if num == practice { break }                         // front to back: what is behind it doesn't matter
            if ours.contains(num) { continue }
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer < 0 || layer >= 20 { continue }            // the menu bar, the Dock, the desktop
            if let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha < 0.1 { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                let x = (b["X"] as? NSNumber)?.doubleValue, let y = (b["Y"] as? NSNumber)?.doubleValue,
                let wd = (b["Width"] as? NSNumber)?.doubleValue, let ht = (b["Height"] as? NSNumber)?.doubleValue,
                wd > 40, ht > 30 else { continue }
            out.append(NSRect(x: x, y: Double(screen0.frame.height) - y - ht, width: wd, height: ht))
        }
        return out
    }

    private func fallbackRect() -> NSRect {
        if let w = window?.window, w.isVisible { return w.frame }
        return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
    }

    static func screenRect(_ v: NSView, _ r: NSRect? = nil) -> NSRect? {
        guard let w = v.window, w.isVisible, !v.isHiddenOrHasHiddenAncestor else { return nil }
        return w.convertToScreen(v.convert(r ?? v.bounds, to: nil))
    }

    private func rect(for a: TutorialAnchor) -> NSRect? {
        let c = window
        switch a {
        case .none:
            return nil
        case .sidebar:
            guard let c = c, !c.sidebarCollapsed else { return nil }
            return Tutorial.screenRect(c.sidebar.scroll)
        case .sidebarPath(let p):
            guard let c = c, !c.sidebarCollapsed else { return nil }
            let t = c.sidebar.table
            for (i, it) in c.sidebar.items.enumerated() {
                if case .place(_, let path, _) = it, path == p {
                    let r = t.rect(ofRow: i)
                    guard t.visibleRect.intersects(r) else { return Tutorial.screenRect(c.sidebar.scroll) }
                    return Tutorial.screenRect(t, r)
                }
            }
            return Tutorial.screenRect(c.sidebar.scroll)
        case .viewButtons:
            return c.flatMap { Tutorial.screenRect($0.pane.viewButtons) }
        case .pathBar:
            return c.flatMap { Tutorial.screenRect($0.pane.pathBar) }
        case .files:
            guard let p = c?.pane else { return nil }
            if p.isContactSheet { return Tutorial.screenRect(p.grid) }
            return Tutorial.screenRect(Tutorial.outer(p.list.table))
        case .file(let name):
            guard let p = c?.pane else { return nil }
            let path = Paths.join(p.currentPath, name)
            if p.isContactSheet {
                if let r = p.grid.nameRect(forPath: path), p.grid.visibleRect.intersects(r) { return Tutorial.screenRect(p.grid, r.insetBy(dx: -4, dy: -4)) }
                return Tutorial.screenRect(p.grid)
            }
            let t = p.list.table
            if let n = p.list.node(forPath: path) {
                let row = t.row(forItem: n)
                if row >= 0 {
                    var r = t.rect(ofRow: row)
                    r.size.width = min(r.width, 360)
                    if t.visibleRect.intersects(r) { return Tutorial.screenRect(t, r) }
                }
            }
            return Tutorial.screenRect(Tutorial.outer(t))
        case .toolTip(let prefix):
            guard let root = c?.window?.contentView else { return nil }
            if let v = Tutorial.find(in: root, where: { ($0.toolTip ?? "").hasPrefix(prefix) && !$0.isHiddenOrHasHiddenAncestor }) {
                return Tutorial.screenRect(v)
            }
            return nil
        case .menu(let title):
            return Tutorial.menuTitleRect(title)
        case .preview:
            return NSApp.windows.first { $0 is PreviewPanel && $0.isVisible }?.frame
        case .window(let prefix):
            return NSApp.windows.first { $0.isVisible && $0.title.hasPrefix(prefix) }?.frame
        case .settingsSection(let id):
            return (NSApp.delegate as? AppDelegate)?.settingsController?.sectionRectOnScreen(id)
        case .settingsPage:
            return (NSApp.delegate as? AppDelegate)?.settingsController?.pageRectOnScreen
        }
    }

    /// A view's scroll view, if it is in one.
    static func outer(_ v: NSView) -> NSView {
        if let s = v.enclosingScrollView { return s }
        return v
    }

    static func find(in v: NSView, where test: (NSView) -> Bool) -> NSView? {
        if test(v) { return v }
        for s in v.subviews { if let f = find(in: s, where: test) { return f } }
        return nil
    }

    /// alpha.169 (user): where the menu titles really are, read once from the menu bar's accessibility
    /// elements (PhotoLab's own, on a background queue with a short timeout); until then, or if macOS doesn't
    /// tell, worked out from the titles' widths.
    private static var menuRects: [String: NSRect] = [:]
    private static var menuRectsAsked = false

    static func readMenuRects() {
        if menuRectsAsked { return }
        menuRectsAsked = true
        let pid = getpid()
        DispatchQueue.global(qos: .userInitiated).async {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1.0)
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef) == .success, let barObj = barRef else {
                Log.shared?.info("TUTORIAL menu bar positions not available (estimated)")
                return
            }
            let bar = barObj as! AXUIElement
            var kidsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &kidsRef) == .success, let kids = kidsRef as? [AXUIElement] else { return }
            var found: [String: NSRect] = [:]
            for (i, k) in kids.enumerated() {
                var tRef: CFTypeRef?, pRef: CFTypeRef?, sRef: CFTypeRef?
                AXUIElementCopyAttributeValue(k, kAXTitleAttribute as CFString, &tRef)
                guard AXUIElementCopyAttributeValue(k, kAXPositionAttribute as CFString, &pRef) == .success,
                    AXUIElementCopyAttributeValue(k, kAXSizeAttribute as CFString, &sRef) == .success,
                    let pv = pRef, let sv = sRef else { continue }
                var pt = CGPoint.zero, sz = CGSize.zero
                AXValueGetValue(pv as! AXValue, .cgPoint, &pt)
                AXValueGetValue(sv as! AXValue, .cgSize, &sz)
                let title = (tRef as? String) ?? ""
                let key = i == 1 ? "PhotoLab" : title           // 0 = the Apple menu, 1 = the app's menu
                if !key.isEmpty, sz.width > 0 { found[key] = NSRect(x: pt.x, y: pt.y, width: sz.width, height: sz.height) }
            }
            DispatchQueue.main.async {
                guard let screen0 = NSScreen.screens.first else { return }
                for (k, r) in found { menuRects[k] = NSRect(x: r.minX, y: screen0.frame.height - r.minY - r.height, width: r.width, height: r.height) }
                Log.shared?.info("TUTORIAL menu bar positions read: \(found.count)")
            }
        }
    }

    /// Where a menu's title is in the menu bar.
    static func menuTitleRect(_ title: String) -> NSRect? {
        if let r = menuRects[title] { return r }
        readMenuRects()
        guard let screen = NSScreen.screens.first, let main = NSApp.mainMenu else { return nil }
        let barH = NSStatusBar.system.thickness
        var x: CGFloat = 46                                        // the Apple menu
        let font = NSFont.menuBarFont(ofSize: 0)
        for (i, item) in main.items.enumerated() where !item.isHidden {
            let t = i == 0 ? (ProcessInfo.processInfo.processName) : item.title
            let f = i == 0 ? NSFont.boldSystemFont(ofSize: font.pointSize) : font
            let w = (t as NSString).size(withAttributes: [.font: f]).width + 20
            if item.title == title || (i == 0 && title == "PhotoLab") {
                return NSRect(x: screen.frame.minX + x - 4, y: screen.frame.maxY - barH, width: w, height: barH)
            }
            x += w
        }
        return nil
    }
}

// MARK: - Helpers the lessons use

extension Tutorial {
    var pane: BrowserPane? { return window?.pane }
    var here: String { return pane?.currentPath ?? "" }
    func at(_ path: String) -> Bool { return Tutorial.trimmed(here) == Tutorial.trimmed(path) }
    static func trimmed(_ p: String) -> String { var s = p; while s.count > 1 && s.hasSuffix("/") { s = String(s.dropLast()) }; return s }
    static func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
    var inSheet: Bool { return pane?.isContactSheet ?? false }
    var selectedNames: [String] {
        guard let p = pane else { return [] }
        let paths = p.isContactSheet ? p.grid.selectedPaths : p.list.selectedPaths()
        return paths.map { Paths.lastComponent($0) }
    }
    func exists(_ path: String) -> Bool { return Sys.exists(path) }
    var previewOpen: Bool { return FastPreview.shared.isVisible }
    var previewGrid: Bool { return FastPreview.shared.showsGrid }
    func windowOpen(_ prefix: String) -> Bool { return NSApp.windows.contains { $0.isVisible && $0.title.hasPrefix(prefix) } }
    var sheetOpen: Bool { return window?.window?.attachedSheet != nil || NSApp.windows.contains { $0.isVisible && $0.isSheet } }
    func facts(_ path: String) -> PhotoFacts? { return pane?.list.factsProvider?(path) }
    func go(_ path: String, sheet: Bool? = nil) {
        guard let p = pane else { return }
        if !at(path) { p.navigate(to: path) }
        if let s = sheet, s != p.isContactSheet {
            if s { p.viewPhotography(nil) } else { p.viewAsList(nil) }
        }
    }
    // MARK: alpha.169 helpers

    /// The practice window's panes, in window coordinates.
    var paneFrames: [NSRect] {
        guard let c = window else { return [] }
        return c.panes.map { $0.view.convert($0.view.bounds, to: nil) }
    }
    /// Two panes side by side (one left of the other, overlapping in height).
    var hasSideBySide: Bool {
        let f = paneFrames
        for a in f { for b in f where a != b && a.maxX <= b.minX + 6 && a.maxY > b.minY + 20 && b.maxY > a.minY + 20 { return true } }
        return false
    }
    /// Two panes stacked (one above the other, overlapping in width).
    var hasStacked: Bool {
        let f = paneFrames
        for a in f { for b in f where a != b && a.maxY <= b.minY + 6 && a.maxX > b.minX + 20 && b.maxX > a.minX + 20 { return true } }
        return false
    }
    func anyPane(at path: String) -> Bool {
        return (window?.panes ?? []).contains { Tutorial.trimmed($0.currentPath) == Tutorial.trimmed(path) }
    }

    /// A window of another program whose name contains this (a plugin: Turnover, InstaBinder ...) is on screen.
    func appWindowOpen(_ owner: String) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let me = Int(getpid())
        return list.contains { w in
            ((w[kCGWindowOwnerPID as String] as? NSNumber)?.intValue ?? me) != me
                && ((w[kCGWindowOwnerName as String] as? String) ?? "").contains(owner)
                && ((w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 1) == 0
        }
    }

    /// A text field of the picture's embedded XMP (e.g. "photoshop:Headline"), "" if none. Read only.
    static func xmpText(_ path: String, _ key: String) -> String {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
            let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return "" }
        if let v = CGImageMetadataCopyStringValueWithPath(meta, nil, key as CFString) { return (v as String).trimmingCharacters(in: .whitespaces) }
        if let tag = CGImageMetadataCopyTagWithPath(meta, nil, key as CFString), let v = CGImageMetadataTagCopyValue(tag) {
            if let s = v as? String { return s }
            if let a = v as? [Any], let first = a.first as? String { return first }
        }
        return ""
    }

    /// alpha.169 (user): the RAW + JPEG lesson needs "one row" on in the list; turned on for the lesson, put back after.
    /// (kept in the defaults, so a quit in between still puts it back at the next launch)
    private static var setsWere: Bool? {
        get { return UserDefaults.standard.object(forKey: "tutorial.setsWere") as? Bool }
        set { UserDefaults.standard.set(newValue, forKey: "tutorial.setsWere") }
    }
    static func setsOnForLesson() {
        guard !FileSets.enabled else { return }
        setsWere = false
        FileSets.enabled = true
        for w in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] { for p in w.panes { p.applySetsSetting() } }
        Log.shared?.info("TUTORIAL list sets on for the RAW + JPEG lesson")
    }
    static func setsBack() {
        guard let was = setsWere else { return }
        setsWere = nil
        FileSets.enabled = was
        for w in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] { for p in w.panes { p.applySetsSetting() } }
        Log.shared?.info("TUTORIAL list sets put back")
    }

    /// alpha.169 (user): the Ingest lesson fills in the Metadata Template - the user's own template is kept aside
    /// and put back when the lesson is left; the practice preset is there only meanwhile.
    static let practicePreset = "Practice Gala (tutorial)"
    private static let templateKeys = ["metadataTemplate", "metadataTemplateModes", "metadataTemplateSeq", "metadataTemplateSeqText"]
    private static var savedTemplate: [String: Any]? {
        get { return UserDefaults.standard.dictionary(forKey: "tutorial.templateAside") }
        set { UserDefaults.standard.set(newValue, forKey: "tutorial.templateAside") }
    }
    static func templateAside() {
        let d = UserDefaults.standard
        if savedTemplate == nil {
            var keep: [String: Any] = [:]
            for k in templateKeys { if let v = d.object(forKey: k) { keep[k] = v } }
            savedTemplate = keep
        }
        // the practice preset: the department's standard fields filled in, the job's own left for the user
        let v: [String: String] = [
            "captionWriter": "Practice Editor", "keywords": "gala, practice, event", "creator": "Practice Photographer",
            "copyright": "Practice Studio", "usageTerms": "For practice use only", "title": "Practice Gala", "event": "Practice Gala",
            "city": "Springfield", "state": "Oregon", "country": "United States", "countryCode": "US", "location": "Main Hall",
            "lcSublocation": "Main Hall", "lcCity": "Springfield", "lcState": "Oregon", "lcCountry": "United States", "lcCountryCode": "US",
            "lsSublocation": "Main Hall", "lsCity": "Springfield", "lsState": "Oregon", "lsCountry": "United States", "lsCountryCode": "US",
            "contactAddress": "1 Main Street", "contactCity": "Springfield", "contactState": "Oregon", "contactZip": "97477",
            "contactCountry": "United States", "contactPhone": "555 0100", "contactEmail": "studio@example.com",
        ]
        var presets = d.dictionary(forKey: "metadataPresets") ?? [:]
        presets[practicePreset] = ["values": v, "ticked": Array(v.keys) + ["caption", "headline", "suppCategories"], "modes": [String: String](),
                                   "rating": 0, "seq": 1] as [String: Any]
        d.set(presets, forKey: "metadataPresets")
        MetadataEditorWindow.template?.close()
        MetadataEditorWindow.template = nil        // opened again, it reads the template afresh
    }
    static func templateBack() {
        let d = UserDefaults.standard
        MetadataEditorWindow.template?.close()     // (it saves itself on closing - put back after that)
        MetadataEditorWindow.template = nil
        if let keep = savedTemplate {
            for k in templateKeys { if let v = keep[k] { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
            savedTemplate = nil
        }
        var presets = d.dictionary(forKey: "metadataPresets") ?? [:]
        presets[practicePreset] = nil
        d.set(presets, forKey: "metadataPresets")
        Log.shared?.info("TUTORIAL Metadata Template put back")
    }

    /// Files (not folders, not hidden) in a folder.
    func files(in dir: String) -> [String] {
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") && !Tutorial.isDir(Paths.join(dir, $0)) }
    }
    /// Every file (not hidden) under a folder.
    func allFiles(under dir: String) -> Int {
        guard let e = FileManager.default.enumerator(atPath: dir) else { return 0 }
        var n = 0
        while let f = e.nextObject() as? String {
            if Paths.lastComponent(f).hasPrefix(".") { continue }
            if !Tutorial.isDir(Paths.join(dir, f)) { n += 1 }
            if n > 5000 { break }
        }
        return n
    }
}

// MARK: - The speech bubble

final class TutorialBubble: NSObject {
    private var panel: NSPanel?
    private let box = TutorialBubbleView()
    private let headLabel = NSTextField(labelWithString: "")
    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let backButton = NSButton(title: "Back", target: nil, action: nil)
    private let skipButton = NSButton(title: "Skip", target: nil, action: nil)
    private let hintButton = NSButton(title: "Show Me", target: nil, action: nil)
    private let nextButton = NSButton(title: "Next", target: nil, action: nil)
    private let pauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let listButton = NSButton(title: "Lessons", target: nil, action: nil)
    private let foldButton = NSButton(title: "Hide", target: nil, action: nil)
    private let stack = NSStackView()
    private var doneAction: ((Bool) -> Void)?
    private var doneMode = false
    private(set) var hintOffered = false
    private var lastTarget: NSRect?
    private var lastFrame = NSRect.zero

    var onNext: (() -> Void)?
    var onBack: (() -> Void)?
    var onSkip: (() -> Void)?
    var onPause: (() -> Void)?
    var onHint: (() -> Void)?
    var onLessons: (() -> Void)?

    static let width: CGFloat = 330
    static let tail: CGFloat = 14

    private func build() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true          // alpha.169 (user): drag it out of the way
        box.wantsLayer = true
        p.contentView = box
        watchDrags(p)
        headLabel.font = NSFont.systemFont(ofSize: 11)
        headLabel.textColor = NSColor(white: 0.25, alpha: 1)
        textLabel.font = NSFont.systemFont(ofSize: 15)
        textLabel.textColor = NSColor(white: 0.08, alpha: 1)
        textLabel.preferredMaxLayoutWidth = TutorialBubble.width - 32
        hintLabel.font = NSFont.systemFont(ofSize: 13)
        hintLabel.textColor = NSColor(calibratedRed: 0.1, green: 0.3, blue: 0.6, alpha: 1)
        hintLabel.preferredMaxLayoutWidth = TutorialBubble.width - 32
        hintLabel.isHidden = true
        for (b, sel) in [(backButton, #selector(backTapped)), (skipButton, #selector(skipTapped)), (hintButton, #selector(hintTapped)),
                         (nextButton, #selector(nextTapped)), (pauseButton, #selector(pauseTapped)), (listButton, #selector(listTapped)),
                         (foldButton, #selector(foldTapped))] {
            b.target = self
            b.action = sel
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = NSFont.systemFont(ofSize: 11)
        }
        nextButton.keyEquivalent = ""
        foldButton.toolTip = "Fold the bubble away into a small tab at the edge of the screen (click the tab to see it again). You can also drag the bubble anywhere."
        let row = NSStackView(views: [pauseButton, listButton, foldButton, NSView(), backButton, skipButton, hintButton, nextButton])
        row.orientation = .horizontal
        row.spacing = 4
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for v in [headLabel, textLabel, hintLabel, row] as [NSView] { stack.addArrangedSubview(v) }
        stack.translatesAutoresizingMaskIntoConstraints = true      // placed by hand (show)
        box.addSubview(stack)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)
        let inner = TutorialBubble.width - 32
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalToConstant: inner),
            headLabel.widthAnchor.constraint(equalToConstant: inner),
            textLabel.widthAnchor.constraint(equalToConstant: inner),
            hintLabel.widthAnchor.constraint(equalToConstant: inner),
        ])
        panel = p
    }

    func configure(head: String, text: String, hint: String?, showNext: Bool, nextTitle: String, canBack: Bool, offerHint: Bool) {
        if panel == nil { build() }
        doneMode = false
        doneAction = nil
        hintOffered = offerHint
        headLabel.stringValue = head
        textLabel.stringValue = text
        hintLabel.stringValue = hint ?? ""
        hintLabel.isHidden = hint == nil
        nextButton.title = nextTitle
        nextButton.isHidden = !showNext
        backButton.isHidden = !canBack
        skipButton.isHidden = showNext
        hintButton.isHidden = !offerHint
        pauseButton.isHidden = false
        listButton.title = "Lessons"
        listButton.isHidden = false
        box.success = false
        lastTarget = nil
    }

    func configureDone(text: String, primary: String, secondary: String, action: @escaping (Bool) -> Void) {
        if panel == nil { build() }
        doneMode = true
        doneAction = action
        headLabel.stringValue = "\u{2713} Done"
        textLabel.stringValue = text
        hintLabel.isHidden = true
        nextButton.title = primary
        nextButton.isHidden = false
        listButton.title = secondary
        listButton.isHidden = false
        backButton.isHidden = true
        skipButton.isHidden = true
        hintButton.isHidden = true
        pauseButton.isHidden = true
        box.success = false
        lastTarget = nil
    }

    func offerHint() {
        hintOffered = true
        hintButton.isHidden = false
        hintButton.highlight(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.hintButton.highlight(false) }
        relayout()
    }

    func showHint(_ text: String) {
        hintLabel.stringValue = text
        hintLabel.isHidden = false
        hintButton.isHidden = true
        relayout()
    }

    func flashSuccess() {
        headLabel.stringValue = "\u{2713} Nice!"
        box.success = true
        nextButton.isHidden = true
        skipButton.isHidden = true
        hintButton.isHidden = true
    }

    private func relayout() {
        lastFrame = .zero
        lastTarget = nil
    }

    /// alpha.169 (user): beside the target, on the side asked for if it fits, never over a window or popover the
    /// user is working in (`avoid`) nor over the target; nowhere free: folded into a small tab at the screen edge.
    /// Dragged by the user: it stays where it was put until the next step.
    func show(pointingAt target: NSRect?, fallback: NSRect, prefer: TutorialSide?, avoid: [NSRect], animated: Bool) {
        guard let p = panel else { return }
        if userFolded { p.orderOut(nil); tab.show(); return }
        if pinned && p.isVisible && !animated { return }
        stack.layoutSubtreeIfNeeded()
        let content = stack.fittingSize
        let bw = content.width, bh = content.height
        let screen = NSScreen.screens.first { s in target.map { s.frame.intersects($0) } ?? s.frame.intersects(fallback) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? fallback
        let t = TutorialBubble.tail
        func clamp(_ f: NSRect) -> NSRect {
            var f = f
            f.origin.y = min(max(f.minY, vis.minY + 4), vis.maxY - f.height - 4)
            f.origin.x = min(max(f.minX, vis.minX + 4), vis.maxX - f.width - 4)
            return f.integral
        }
        typealias Option = (frame: NSRect, edge: TutorialBubbleView.Edge, tip: NSPoint)
        var options: [Option] = []
        if let r = target {
            let cy = min(max(r.midY, vis.minY + 40), vis.maxY - 40)
            let cx = min(max(r.midX, vis.minX + bw / 2), vis.maxX - bw / 2)
            var order: [TutorialSide] = [.right, .left, .below, .above]
            if let pf = prefer { order.removeAll { $0 == pf }; order.insert(pf, at: 0) }
            for side in order {
                switch side {
                case .right where r.maxX + t + bw + 8 <= vis.maxX:
                    options.append((clamp(NSRect(x: r.maxX + 4, y: cy - bh / 2, width: bw + t, height: bh)), .left, NSPoint(x: r.maxX, y: cy)))
                case .left where r.minX - t - bw - 8 >= vis.minX:
                    options.append((clamp(NSRect(x: r.minX - 4 - bw - t, y: cy - bh / 2, width: bw + t, height: bh)), .right, NSPoint(x: r.minX, y: cy)))
                case .below where r.minY - t - bh - 8 >= vis.minY:
                    options.append((clamp(NSRect(x: cx - bw / 2, y: r.minY - 4 - bh - t, width: bw, height: bh + t)), .top, NSPoint(x: r.midX, y: r.minY)))
                case .above where r.maxY + t + bh + 8 <= vis.maxY:
                    options.append((clamp(NSRect(x: cx - bw / 2, y: r.maxY + 4, width: bw, height: bh + t)), .bottom, NSPoint(x: r.midX, y: r.maxY)))
                default: break
                }
            }
        }
        // no target (or no room beside it): over the practice window, then the screen's corners
        for f in [NSRect(x: fallback.midX - bw / 2, y: fallback.maxY - bh - 90, width: bw, height: bh),
                  NSRect(x: vis.maxX - bw - 20, y: vis.minY + 20, width: bw, height: bh),
                  NSRect(x: vis.maxX - bw - 20, y: vis.maxY - bh - 20, width: bw, height: bh),
                  NSRect(x: vis.minX + 20, y: vis.minY + 20, width: bw, height: bh)] {
            options.append((clamp(f), .none, NSPoint(x: f.midX, y: f.maxY)))
        }
        func covered(_ f: NSRect) -> CGFloat {
            var a: CGFloat = 0
            for o in avoid { let i = f.intersection(o); if !i.isNull { a += i.width * i.height } }
            if let r = target { let i = f.intersection(r); if !i.isNull { a += i.width * i.height } }
            return a
        }
        var best = options[0], bestCover = covered(options[0].frame)
        for o in options where bestCover > 0 {
            let c = covered(o.frame)
            if c < bestCover { best = o; bestCover = c }
        }
        // nowhere free enough: fold away into the tab (the user opens it when wanted)
        if bestCover > best.frame.width * best.frame.height * 0.25 && !forcedOpen {
            p.orderOut(nil)
            tab.show()
            return
        }
        tab.hide()
        let frame = best.frame
        let moved = frame != lastFrame
        if !moved && p.isVisible && !animated { return }
        lastFrame = frame
        lastTarget = target
        box.edge = best.edge
        box.tipPoint = NSPoint(x: best.tip.x - frame.minX, y: best.tip.y - frame.minY)
        // the stack sits in the box beside the tail
        stack.frame = NSRect(x: best.edge == .left ? t : 0, y: best.edge == .bottom ? t : 0, width: bw, height: bh)
        settingFrame = true
        p.setFrame(frame, display: true)
        settingFrame = false
        box.needsDisplay = true
        if !p.isVisible { p.alphaValue = 1; p.orderFrontRegardless() }
        if animated, let layer = box.layer {
            let tp = box.tipPoint
            var from = CATransform3DMakeTranslation(tp.x, tp.y, 0)
            from = CATransform3DScale(from, 0.08, 0.08, 1)
            from = CATransform3DTranslate(from, -tp.x, -tp.y, 0)
            let grow = CABasicAnimation(keyPath: "transform")
            grow.fromValue = NSValue(caTransform3D: from)
            grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            grow.duration = 0.28
            grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            layer.add(grow, forKey: "grow")
            layer.add(fade, forKey: "fade")
        }
    }

    // MARK: alpha.169: dragged, folded away

    /// Moved by the user (dragged): stays there until the next step.
    private(set) var pinned = false
    /// Folded into the tab by the Hide button: stays folded until the tab is clicked.
    private var userFolded = false
    /// Opened from the tab although windows are in the way: shown anyway (until the next step).
    private var forcedOpen = false
    private var settingFrame = false
    private let tab = TutorialTab()

    /// A new step: placed afresh.
    func resetPlacement() {
        pinned = false
        forcedOpen = false
    }

    /// The bubble's and the tab's window numbers (not windows to keep clear of).
    var windowNumbers: [Int] { return [panel?.windowNumber ?? -1, tab.windowNumber] }

    private func watchDrags(_ p: NSPanel) {
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
            guard let s = self, !s.settingFrame else { return }
            s.pinned = true
        }
        tab.onOpen = { [weak self] in
            guard let s = self else { return }
            s.userFolded = false
            s.forcedOpen = true
            s.tab.hide()
            s.lastFrame = .zero
            s.onReplace?()
        }
    }

    /// Asks the tutorial to place the bubble again (after the tab was clicked).
    var onReplace: (() -> Void)?

    @objc private func foldTapped() {
        userFolded = true
        panel?.orderOut(nil)
        tab.show()
    }

    func hide() {
        panel?.orderOut(nil)
        tab.hide()
    }

    @objc private func nextTapped() {
        if doneMode { let a = doneAction; doneAction = nil; doneMode = false; a?(true); return }
        onNext?()
    }
    @objc private func backTapped() { onBack?() }
    @objc private func skipTapped() { onSkip?() }
    @objc private func hintTapped() { onHint?() }
    @objc private func pauseTapped() { onPause?() }
    @objc private func listTapped() {
        if doneMode { let a = doneAction; doneAction = nil; doneMode = false; a?(false); return }
        onLessons?()
    }
}

/// The bubble's shape: a rounded box with a tail on one side.
final class TutorialBubbleView: NSView {
    enum Edge { case none, left, right, top, bottom }
    var edge: Edge = .none { didSet { needsDisplay = true } }
    var tipPoint = NSPoint.zero
    var success = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let t = TutorialBubble.tail
        var body = bounds
        switch edge {
        case .left: body.origin.x += t; body.size.width -= t
        case .right: body.size.width -= t
        case .top: body.size.height -= t
        case .bottom: body.origin.y += t; body.size.height -= t
        case .none: break
        }
        body = body.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: body, xRadius: 12, yRadius: 12)
        let tip = NSPoint(x: min(max(tipPoint.x, 0), bounds.width), y: min(max(tipPoint.y, 0), bounds.height))
        let tri = NSBezierPath()
        switch edge {
        case .left:
            let y = min(max(tip.y, body.minY + 18), body.maxY - 18)
            tri.move(to: NSPoint(x: body.minX + 1, y: y - 10)); tri.line(to: NSPoint(x: 1, y: y)); tri.line(to: NSPoint(x: body.minX + 1, y: y + 10))
        case .right:
            let y = min(max(tip.y, body.minY + 18), body.maxY - 18)
            tri.move(to: NSPoint(x: body.maxX - 1, y: y - 10)); tri.line(to: NSPoint(x: bounds.maxX - 1, y: y)); tri.line(to: NSPoint(x: body.maxX - 1, y: y + 10))
        case .top:
            let x = min(max(tip.x, body.minX + 18), body.maxX - 18)
            tri.move(to: NSPoint(x: x - 10, y: body.maxY - 1)); tri.line(to: NSPoint(x: x, y: bounds.maxY - 1)); tri.line(to: NSPoint(x: x + 10, y: body.maxY - 1))
        case .bottom:
            let x = min(max(tip.x, body.minX + 18), body.maxX - 18)
            tri.move(to: NSPoint(x: x - 10, y: body.minY + 1)); tri.line(to: NSPoint(x: x, y: 1)); tri.line(to: NSPoint(x: x + 10, y: body.minY + 1))
        case .none: break
        }
        tri.close()
        let fill = success ? NSColor(calibratedRed: 0.86, green: 0.97, blue: 0.86, alpha: 1) : NSColor(calibratedRed: 1, green: 0.98, blue: 0.88, alpha: 1)
        fill.setFill()
        path.fill()
        if edge != .none { tri.fill() }
        NSColor(calibratedRed: 0.95, green: 0.62, blue: 0.1, alpha: 1).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

// MARK: - The pulsing outline

final class TutorialHighlight {
    private var panel: NSPanel?
    private let ring = TutorialRingView()
    private var shown = NSRect.zero
    var windowNumber: Int { return panel?.windowNumber ?? -1 }

    /// alpha.169 (user): a menu in the menu bar - an arrow under it, pointing up at its name (not a box).
    /// Returns where the arrow is (the bubble points at it).
    @discardableResult
    func showArrow(under r: NSRect) -> NSRect {
        let frame = NSRect(x: r.midX - 22, y: r.minY - 66, width: 44, height: 62).integral
        ring.arrow = true
        show(frame: frame)
        return frame
    }

    func show(around r: NSRect) {
        ring.arrow = false
        show(frame: r.insetBy(dx: -8, dy: -8).integral)
    }

    private func show(frame: NSRect) {
        if panel == nil {
            let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            ring.wantsLayer = true
            p.contentView = ring
            panel = p
        }
        guard let p = panel else { return }
        if frame != shown || !p.isVisible {
            shown = frame
            p.setFrame(frame, display: true)
            ring.needsDisplay = true
            if !p.isVisible {
                p.orderFrontRegardless()
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1
                pulse.toValue = 0.3
                pulse.duration = 0.8
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                ring.layer?.add(pulse, forKey: "pulse")
            }
        }
    }

    func hide() {
        panel?.orderOut(nil)
        ring.layer?.removeAllAnimations()
        shown = .zero
    }
}

final class TutorialRingView: NSView {
    var arrow = false
    override func draw(_ dirtyRect: NSRect) {
        if arrow {
            // an arrow pointing up: head at the top, shaft below
            let w = bounds.width, h = bounds.height
            let a = NSBezierPath()
            a.move(to: NSPoint(x: w / 2, y: h - 2))
            a.line(to: NSPoint(x: w - 4, y: h - 24))
            a.line(to: NSPoint(x: w / 2 + 8, y: h - 24))
            a.line(to: NSPoint(x: w / 2 + 8, y: 4))
            a.line(to: NSPoint(x: w / 2 - 8, y: 4))
            a.line(to: NSPoint(x: w / 2 - 8, y: h - 24))
            a.line(to: NSPoint(x: 4, y: h - 24))
            a.close()
            NSColor(calibratedRed: 0.95, green: 0.62, blue: 0.1, alpha: 1).setFill()
            a.fill()
            NSColor.white.setStroke()
            a.lineWidth = 1.5
            a.stroke()
            return
        }
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 8, yRadius: 8)
        p.lineWidth = 4
        NSColor(calibratedRed: 0.95, green: 0.62, blue: 0.1, alpha: 1).setStroke()
        p.stroke()
    }
}

// MARK: - Paused: a small pill at the bottom right

final class TutorialPausePill: NSObject {
    private var panel: NSPanel?
    var onContinue: (() -> Void)?
    var onEnd: (() -> Void)?

    func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 44), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            let v = TutorialBubbleView(frame: NSRect(x: 0, y: 0, width: 330, height: 44))
            v.edge = .none
            let label = NSTextField(labelWithString: "Tutorial paused")
            label.font = NSFont.boldSystemFont(ofSize: 12)
            label.textColor = NSColor(white: 0.1, alpha: 1)
            let cont = NSButton(title: "Continue", target: self, action: #selector(contTapped))
            let end = NSButton(title: "End Tutorial", target: self, action: #selector(endTapped))
            for b in [cont, end] { b.bezelStyle = .rounded; b.controlSize = .small }
            let row = NSStackView(views: [label, cont, end])
            row.orientation = .horizontal
            row.spacing = 8
            row.frame = NSRect(x: 14, y: 8, width: 302, height: 28)
            v.addSubview(row)
            p.contentView = v
            panel = p
        }
        guard let p = panel, let vis = NSScreen.main?.visibleFrame else { return }
        p.setFrameOrigin(NSPoint(x: vis.maxX - 350, y: vis.minY + 20))
        p.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    @objc private func contTapped() { onContinue?() }
    @objc private func endTapped() { onEnd?() }
}

/// alpha.169 (user): the bubble folded away - a small tab at the right edge of the screen; click: the bubble again.
final class TutorialTab: NSObject {
    private var panel: NSPanel?
    var onOpen: (() -> Void)?
    var windowNumber: Int { return panel?.windowNumber ?? -1 }

    func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let v = TutorialBubbleView(frame: NSRect(x: 0, y: 0, width: 150, height: 40))
            let b = NSButton(title: "\u{25C0} Tutorial step", target: self, action: #selector(openTapped))
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.frame = NSRect(x: 12, y: 7, width: 126, height: 26)
            b.toolTip = "Show the tutorial's speech bubble again (it was folded away so it doesn't cover a window you are using)"
            v.addSubview(b)
            p.contentView = v
            panel = p
        }
        guard let p = panel, let vis = NSScreen.main?.visibleFrame else { return }
        p.setFrameOrigin(NSPoint(x: vis.maxX - 156, y: vis.midY))
        if !p.isVisible { p.orderFrontRegardless() }
    }

    func hide() { panel?.orderOut(nil) }

    @objc private func openTapped() { onOpen?() }
}

/// "Making the practice folder..." while it is made.
final class TutorialWaitPanel {
    private let panel: NSPanel
    init(_ text: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 70), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "PhotoLab Tutorial"
        let label = NSTextField(labelWithString: text)
        let spin = NSProgressIndicator(frame: NSRect(x: 20, y: 25, width: 20, height: 20))
        spin.style = .spinning
        spin.controlSize = .small
        spin.startAnimation(nil)
        label.frame = NSRect(x: 50, y: 24, width: 240, height: 20)
        panel.contentView?.addSubview(spin)
        panel.contentView?.addSubview(label)
        panel.center()
        panel.orderFrontRegardless()
    }
    func close() { panel.orderOut(nil) }
}

// MARK: - The lesson list

final class TutorialListWindow: NSWindowController {
    private let rows = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "PhotoLab Tutorial"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 480, height: 420)
        super.init(window: w)
        let tm = ThemeManager.shared
        let content = FillView()
        content.fillColor = tm.background
        w.contentView = content
        let intro = NSTextField(wrappingLabelWithString: "Short lessons, each a few small tasks. A speech bubble shows where to click; PhotoLab checks each task and moves on. Practise freely: while the tutorial runs, PhotoLab only changes files in its practice folder (PhotoLab Practice, in your home folder) and nothing in Elvis.")
        intro.font = tm.font
        intro.textColor = tm.text
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let doc = FlippedStackHolder()
        doc.translatesAutoresizingMaskIntoConstraints = false
        rows.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(rows)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: doc.topAnchor, constant: 4),
            rows.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 4),
            rows.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -4),
            rows.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -4),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        let cont = NSButton(title: "Continue", target: self, action: #selector(continueTapped))
        cont.keyEquivalent = "\r"
        let reset = NSButton(title: "Reset Practice Folder", target: self, action: #selector(resetTapped))
        let end = NSButton(title: "End Tutorial", target: self, action: #selector(endTapped))
        let buttons = NSStackView(views: [reset, end, NSView(), cont])
        buttons.orientation = .horizontal
        status.font = tm.smallFont
        status.textColor = tm.secondaryText
        for v in [intro, scroll, status, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            intro.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            intro.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            intro.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            buttons.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        w.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func refresh() {
        let tm = ThemeManager.shared
        for v in rows.arrangedSubviews { rows.removeArrangedSubview(v); v.removeFromSuperview() }
        let done = Tutorial.shared.completed
        for (i, l) in Tutorial.shared.lessons.enumerated() {
            let mark = NSTextField(labelWithString: done.contains(l.id) ? "\u{2713}" : "\u{25CB}")
            mark.font = NSFont.boldSystemFont(ofSize: 15)
            mark.textColor = done.contains(l.id) ? NSColor.systemGreen : tm.secondaryText
            mark.widthAnchor.constraint(equalToConstant: 20).isActive = true
            let title = NSTextField(labelWithString: "\(i + 1). \(l.title)  \u{00B7}  about \(l.minutes) min")
            title.font = NSFont.boldSystemFont(ofSize: 13)
            title.textColor = tm.text
            let blurb = NSTextField(wrappingLabelWithString: l.blurb)
            blurb.font = tm.smallFont
            blurb.textColor = tm.secondaryText
            blurb.preferredMaxLayoutWidth = 360
            let texts = NSStackView(views: [title, blurb])
            texts.orientation = .vertical
            texts.alignment = .leading
            texts.spacing = 2
            let start = NSButton(title: done.contains(l.id) ? "Again" : "Start", target: self, action: #selector(startTapped(_:)))
            start.tag = i
            start.bezelStyle = .rounded
            let row = NSStackView(views: [mark, texts, NSView(), start])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        let n = done.count, total = Tutorial.shared.lessons.count
        status.stringValue = "\(n) of \(total) lessons done." + (Tutorial.shared.resumeTitle.map { " Continue goes on with \u{201C}\($0)\u{201D}." } ?? "")
            + (TutorialPractice.exists ? " Practice folder: PhotoLab Practice in your home folder." : "")
    }

    @objc private func startTapped(_ sender: NSButton) { Tutorial.shared.start(lesson: sender.tag) }
    @objc private func continueTapped() { Tutorial.shared.continueWhereLeft() }
    @objc private func endTapped() {
        Tutorial.shared.end()
        refresh()
        status.stringValue = "The tutorial is ended: PhotoLab works as usual again. The practice folder stays in your home folder."
    }
    @objc private func resetTapped() {
        let a = ThemedAlert()
        a.messageText = "Make the practice folder new again?"
        a.informativeText = "Your changes in PhotoLab Practice go to the Trash with the old folder, and a new one is made. Nothing else is touched."
        a.addButton(withTitle: "Reset")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let fenceWasOn = FileFence.shared.isOn
        if !fenceWasOn { FileFence.shared.set([TutorialPractice.root], own: { p in AppFiles.shared?.isOwned(p) ?? false }) }
        status.stringValue = "Making the practice folder again\u{2026}"
        TutorialPractice.reset { [weak self] err in
            if !fenceWasOn && !Tutorial.shared.isOn { FileFence.shared.set([], own: nil) }
            self?.refresh()
            if let e = err { self?.status.stringValue = e }
            Tutorial.shared.window?.pane.refresh(nil)
        }
    }
}

final class FlippedStackHolder: NSView {
    override var isFlipped: Bool { return true }
}
