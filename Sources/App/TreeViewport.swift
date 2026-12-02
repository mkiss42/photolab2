// TreeViewport.swift  (PhotoLab alpha.89)
// The one rule for watching folders in a tree (the list view's folder triangles and the combo window's
// trees): an open folder is watched while its contents are on screen - its own row or any of its rows'
// children in the visible part of the tree. Worked out 0.3 s after scrolling, resizing, opening or closing
// settles (a pass over the rows on screen, nothing read); a folder that left the screen keeps its watch for
// 10 s (ViewportPlan), then it is dropped. A folder that comes back on screen without a watch is listed
// again by its owner and watched (a moment of the old listing, then the update). Hidden windows keep their
// watches (their trees count as they were last seen). The owner does the watching; this decides which.

import AppKit

final class TreeViewport {
    static let settle: TimeInterval = 0.3

    private weak var outline: NSOutlineView?
    private let plan = ViewportPlan(grace: 10)
    private let pathOf: (Any) -> String?
    private let watched: () -> Set<String>
    private let apply: (_ start: Set<String>, _ stop: Set<String>) -> Void
    private var pending = false
    private var later: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    /// `pathOf`: an item's folder (nil: not a folder to watch). `watched`: the folders of this tree the
    /// owner watches now (not its fixed ones, e.g. the list's own folder). `apply`: start / stop watching.
    init(outline: NSOutlineView, pathOf: @escaping (Any) -> String?, watched: @escaping () -> Set<String>,
         apply: @escaping (_ start: Set<String>, _ stop: Set<String>) -> Void) {
        self.outline = outline
        self.pathOf = pathOf
        self.watched = watched
        self.apply = apply
        let nc = NotificationCenter.default
        let again: (Notification) -> Void = { [weak self] _ in self?.setNeedsUpdate() }
        if let clip = outline.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main, using: again))
        }
        outline.postsFrameChangedNotifications = true
        observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: outline, queue: .main, using: again))
        observers.append(nc.addObserver(forName: NSOutlineView.itemDidExpandNotification, object: outline, queue: .main, using: again))
        observers.append(nc.addObserver(forName: NSOutlineView.itemDidCollapseNotification, object: outline, queue: .main, using: again))
    }

    deinit { invalidate() }

    func invalidate() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        later?.cancel()
        later = nil
    }

    /// Something on screen may have changed (also called by owners after a reload or a view switch).
    func setNeedsUpdate() {
        if pending { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + TreeViewport.settle) { [weak self] in
            guard let s = self else { return }
            s.pending = false
            s.update()
        }
    }

    /// Folders closed or gone: no grace for them (the owner stops their watches itself).
    func forget(_ paths: Set<String>) { plan.forget(paths) }

    /// The folders whose contents are on screen now (none while the tree is hidden or has no window -
    /// a hidden window keeps what it had, see the header).
    private func wanted(_ o: NSOutlineView) -> Set<String>? {
        guard let w = o.window else { return [] }
        if !w.isVisible || w.isMiniaturized { return nil }          // hidden window: keep as it is
        if o.isHiddenOrHasHiddenAncestor { return [] }               // e.g. the list while the Contact Sheet shows
        var out = Set<String>()
        let rows = o.rows(in: o.visibleRect)
        if rows.length <= 0 { return out }
        for r in rows.location..<(rows.location + rows.length) {
            guard let item = o.item(atRow: r) else { continue }
            if o.isItemExpanded(item), let p = pathOf(item) { out.insert(p) }
            if let parent = o.parent(forItem: item), o.isItemExpanded(parent), let p = pathOf(parent) { out.insert(p) }
        }
        return out
    }

    private func update() {
        later?.cancel()
        later = nil
        guard let o = outline, let want = wanted(o) else { return }
        let r = plan.plan(wanted: want, watched: watched())
        if !r.start.isEmpty || !r.stop.isEmpty { apply(r.start, r.stop) }
        if let next = r.next {
            let item = DispatchWorkItem { [weak self] in self?.update() }
            later = item
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, next.timeIntervalSinceNow + 0.05), execute: item)
        }
    }
}
