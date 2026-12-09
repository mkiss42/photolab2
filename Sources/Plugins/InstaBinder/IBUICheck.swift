// IBUICheck.swift - alpha.135: checks of InstaBinder's own controls, drawn off screen in the self-test (CI), so a
// button without its outline, a progress bar that draws nothing or a tab X that does not answer fails the build
// instead of being found by the user.

import AppKit

final class IBUICheckTarget: NSObject {
    var closed = -1, chosen = -1
    @objc func closeTab(_ sender: Any?) { closed = (sender as? IBTabStrip)?.closingSegment ?? -2 }
    @objc func chooseTab(_ sender: Any?) { chosen = (sender as? IBTabStrip)?.selectedSegment ?? -2 }
}

enum IBUICheck {
    /// The view drawn into a bitmap (its own size, 1x), or nil.
    static func render(_ v: NSView) -> NSBitmapImageRep? {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep
    }

    /// The colour at (x, y) in view points (y from the bottom), as RGB + alpha 0...1.
    static func rgb(_ rep: NSBitmapImageRep, _ v: NSView, _ x: CGFloat, _ y: CGFloat) -> (Double, Double, Double, Double) {
        let sx = CGFloat(rep.pixelsWide) / max(1, v.bounds.width), sy = CGFloat(rep.pixelsHigh) / max(1, v.bounds.height)
        let px = min(rep.pixelsWide - 1, max(0, Int(x * sx))), py = min(rep.pixelsHigh - 1, max(0, Int((v.bounds.height - y) * sy)))
        guard let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB) else { return (0, 0, 0, 0) }
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), Double(c.alphaComponent))
    }

    /// Two colours apart (a transparent pixel and a drawn black one differ by their alpha).
    static func differ(_ a: (Double, Double, Double, Double), _ b: (Double, Double, Double, Double)) -> Bool {
        return abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) + abs(a.3 - b.3) > 0.12
    }

    /// Runs the checks: (code, what, passed, detail) each, for the self-test to count.
    static func run() -> [(code: String, what: String, ok: Bool, detail: String)] {
        var out: [(code: String, what: String, ok: Bool, detail: String)] = []
        func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String) { out.append((code: code, what: what, ok: ok, detail: detail)) }
        _ = NSApplication.shared

        // The progress bar draws its fill: left of the fraction differs from right of it; empty and full both draw.
        let pv = IBProgressView(frame: NSRect(x: 0, y: 0, width: 300, height: 20))
        pv.fraction = 0.5
        var progressOK = false
        var pDetail = "no bitmap"
        if let r = render(pv) {
            let left = rgb(r, pv, 40, 4), right = rgb(r, pv, 260, 4)
            pv.fraction = 1
            let full = render(pv).map { rgb($0, pv, 260, 4) } ?? (0, 0, 0, 0)
            progressOK = differ(left, right) && !differ(left, full)
            pDetail = "left \(left) right \(right) full \(full)"
        }
        let text = IBProgress.text(fraction: 0.426, waiting: 2, title: "Binder")
        check("T-IB-32", "export progress bar: drawn by InstaBinder, filled up to its fraction; its text", progressOK
              && text == "Exporting 43 % \u{00B7} 2 waiting \u{2014} Binder", pDetail + " / " + text)

        // The top bar: New, Live, Open, Close in this order at the right, 6 points apart, each with an outline;
        // Apply (when shown) before New; the tabs end left of the first button.
        let top = NSView(frame: NSRect(x: 0, y: 0, width: 1360, height: 40))
        let tabs = IBTabStrip(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
        top.addSubview(tabs)
        let bs = IBTopBar.titles.map { IBOutlineButton.make($0, nil, nil) }
        let apply = IBOutlineButton.make("Apply (2)", nil, nil)
        for b in [apply] + bs { top.addSubview(b); IBTheme.style(b) }
        apply.isHidden = true
        IBTopBar.layout([apply] + bs, in: top, tabs: tabs)
        var orderOK = abs(bs.last!.frame.maxX - 1350) < 0.5
        for i in 1..<bs.count where abs(bs[i].frame.minX - bs[i - 1].frame.maxX - IBTopBar.gap) > 0.5 { orderOK = false }
        orderOK = orderOK && !bs.contains { !($0.frame.width >= 60 && $0.frame.width < 200 && $0.frame.minY >= 0 && $0.frame.maxY <= 40) }
        orderOK = orderOK && tabs.frame.maxX < bs[0].frame.minX
        let groupWidth = bs.last!.frame.maxX - bs[0].frame.minX
        apply.isHidden = false
        IBTopBar.layout([apply] + bs, in: top, tabs: tabs)
        let applyOK = abs(bs[0].frame.minX - apply.frame.maxX - IBTopBar.gap) < 0.5 && abs(bs.last!.frame.maxX - 1350) < 0.5 && tabs.frame.maxX < apply.frame.minX
        var outlineOK = false
        var oDetail = "no bitmap"
        let b0 = bs[0]
        b0.frame = NSRect(x: 0, y: 0, width: b0.frame.width, height: 26)
        if let r = render(b0) {
            let edge = rgb(r, b0, 1, 13), inside = rgb(r, b0, 5, 13)
            outlineOK = differ(edge, inside)
            oDetail = "edge \(edge) inside \(inside)"
        }
        check("T-IB-33", "top bar: New Binder, Live Binder, Open Binder, Close Binder at the right, close together, outlined; Apply before them; tabs to the left",
              orderOK && applyOK && outlineOK && groupWidth < 600,
              "order \(orderOK) apply \(applyOK) outline \(outlineOK) (\(oDetail)) width \(groupWidth) frames \(bs.map { $0.frame })")

        // A tab's X sends the close action for that tab; elsewhere on the chip it is chosen.
        let strip = IBTabStrip(frame: NSRect(x: 0, y: 0, width: 600, height: 24))
        let t = IBUICheckTarget()
        strip.target = t
        strip.action = #selector(IBUICheckTarget.chooseTab(_:))
        strip.closeAction = #selector(IBUICheckTarget.closeTab(_:))
        strip.segmentCount = 3
        for i in 0..<3 { strip.setLabel("Binder \(i + 1)", forSegment: i) }
        strip.selectedSegment = 0
        let x1 = strip.closeRect(1)
        strip.click(at: NSPoint(x: x1.midX, y: x1.midY))
        let closedOK = t.closed == 1 && strip.selectedSegment == 0 && t.chosen == -1
        let c2 = strip.chipRects()[2]
        strip.click(at: NSPoint(x: c2.minX + 12, y: c2.midY))
        let chosenOK = t.chosen == 2 && t.closed == 1
        // drawn on its bar, as in the window: the X differs from the chip around it, on the chosen tab and another
        let bar = IBBar(frame: NSRect(x: 0, y: 0, width: 600, height: 24), line: .none)
        bar.addSubview(strip)
        var xDrawn = false
        var xDetail = "no bitmap"
        if let r = render(bar) {
            let a = strip.closeRect(2), b = strip.closeRect(0)
            // off the X: the chip's own padding left of its name (inside its outline, before the text)
            let ca = strip.chipRects()[2], cb = strip.chipRects()[0]
            let onA = rgb(r, bar, a.midX, a.midY), offA = rgb(r, bar, ca.minX + 5, ca.midY)
            let onB = rgb(r, bar, b.midX, b.midY), offB = rgb(r, bar, cb.minX + 5, cb.midY)
            xDrawn = differ(onA, offA) && differ(onB, offB)
            xDetail = "chosen \(onA) vs \(offA), other \(onB) vs \(offB)"
        }
        check("T-IB-34", "binder tabs: an X on each, clicking it asks to close that tab; clicking the tab chooses it",
              closedOK && chosenOK && xDrawn && x1.width > 8, "closed \(t.closed) chosen \(t.chosen) selected \(strip.selectedSegment) x drawn \(xDrawn) (\(xDetail)) x \(x1)")

        // alpha.136 (user): each tab as wide as its whole name; the widest shrink (equally) only when they don't fit
        let fitOK = IBTabStrip.fit([100, 100, 100], into: 600, minimum: 70) == [100, 100, 100]
            && IBTabStrip.fit([100, 300, 200], into: 400, minimum: 70) == [100, 150, 150]
            && IBTabStrip.fit([300, 300, 300, 300], into: 200, minimum: 70) == [70, 70, 70, 70]
        let wide = IBTabStrip(frame: NSRect(x: 0, y: 0, width: 1000, height: 24))
        wide.segmentCount = 3
        wide.setLabel("A", forSegment: 0)
        wide.setLabel("A rather long binder name for the event", forSegment: 1)
        wide.setLabel("Second binder", forSegment: 2)
        let wr = wide.chipRects()
        let wideOK = wr.count == 3 && wr[1].width > wr[2].width && wr[2].width > wr[0].width && (wr.last?.maxX ?? 9999) <= 1000
            && wr[1].width > 260
        let narrow = IBTabStrip(frame: NSRect(x: 0, y: 0, width: 330, height: 24))
        narrow.segmentCount = 3
        for i in 0..<3 { narrow.setLabel("A rather long binder name number \(i + 1)", forSegment: i) }
        let nr = narrow.chipRects()
        let narrowOK = nr.count == 3 && abs(nr[0].width - nr[2].width) < 0.5 && (nr.last?.maxX ?? 9999) <= 330.5
        check("T-IB-36", "binder tabs as wide as their names; when they don't fit, the widest shrink equally",
              fitOK && wideOK && narrowOK, "fit \(fitOK) wide \(wr.map { $0.width }) narrow \(nr.map { $0.width })")
        return out
    }
}
