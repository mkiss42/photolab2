// BinderDrop - InDesign engine (ExtendScript, ES3 only: no JSON, no indexOf, no trim)
// The app prepends:  var JOB_FILE = "/path/to/job.json";
// PhotoLab's BinderDrop plugin prepends  var JOB = {...};  instead and reads the result as the script's
// value (the last line, ser(R)), so no job or result file is written.
// Job actions: ping | import_preset | make | combine | binder_sync | binder_reorder | binder_export
//              | binder_edit | binder_close | binder_status | binder_pages
// Binder pages are tagged with page.insertLabel("bd_id", <BinderDrop page id>), so BinderDrop can find
// them again after the user reorders, adds or deletes pages in InDesign.

var R = { ok: false, log: [] };
function L(s) { R.log.push(String(s)); }

function ser(v) {
    if (v === null || v === undefined) return "null";
    var t = typeof v;
    if (t === "number" || t === "boolean") return String(v);
    if (t === "string") {
        var out = "\"";
        for (var i = 0; i < v.length; i++) {
            var c = v.charAt(i), code = v.charCodeAt(i);
            if (c === "\"") out += "\\\"";
            else if (c === "\\") out += "\\\\";
            else if (code < 32 || code > 126) {
                var h = code.toString(16);
                while (h.length < 4) h = "0" + h;
                out += "\\u" + h;
            } else out += c;
        }
        return out + "\"";
    }
    if (v instanceof Array) {
        var a = [];
        for (var j = 0; j < v.length; j++) a.push(ser(v[j]));
        return "[" + a.join(",") + "]";
    }
    var p = [];
    for (var k in v) if (v.hasOwnProperty(k)) p.push(ser(k) + ":" + ser(v[k]));
    return "{" + p.join(",") + "}";
}

function readJob() {
    if (typeof JOB !== "undefined") return JOB;
    var f = File(JOB_FILE);
    f.encoding = "UTF-8";
    if (!f.open("r")) throw new Error("Cannot read job file " + JOB_FILE);
    var t = f.read();
    f.close();
    return eval("(" + t + ")");
}

function writeResult(path) {
    var f = File(path);
    f.encoding = "UTF-8";
    f.open("w");
    f.write(ser(R));
    f.close();
}

function presetNames() {
    var n = [], ps = app.pdfExportPresets;
    for (var i = 0; i < ps.length; i++) n.push(ps[i].name);
    return n;
}

function inList(list, s) {
    for (var i = 0; i < list.length; i++) if (list[i] === s) return true;
    return false;
}

function findStyle(doc, name, fallbackCenter) {
    var s = doc.paragraphStyles.itemByName(name);
    if (s.isValid) return s;
    if (fallbackCenter) {
        L("Paragraph style '" + name + "' missing - creating it");
        s = doc.paragraphStyles.add({ name: name, justification: Justification.CENTER_ALIGN });
        return s;
    }
    return doc.paragraphStyles[1]; // [Basic Paragraph]
}

function rotateCW90(item) {
    // counterclockwiseRotationAngle -90 == 90 degrees clockwise, same as the sample pages
    item.transform(CoordinateSpaces.PASTEBOARD_COORDINATES, AnchorPoint.CENTER_ANCHOR,
        app.transformationMatrices.add({ counterclockwiseRotationAngle: -90 }));
}

function setText(tf, text, style) {
    tf.contents = text;
    tf.texts[0].appliedParagraphStyle = style;
    try { tf.texts[0].clearOverrides(OverrideType.ALL); } catch (e) {}
    tf.textFramePreferences.firstBaselineOffset = FirstBaseline.LEADING_OFFSET;
}

// ---------- page geometry (points, page origin top-left, letter landscape 792 x 612) ----------
// Mirrors the user's sample document exactly for 3:2 photos; other ratios scale down to stay on the page.
function layoutFor(L_, pw, ph, imgW, imgH) {
    var c = L_;
    var portrait = imgH > imgW * 1.0005;
    var g = { portrait: portrait };
    if (!portrait) {
        var aspect = imgW / imgH;                      // >= 1
        var W = c.hFrameWidth, H = W / aspect;
        var maxH = 2 * (ph / 2 - c.edgeMin - c.captionDepth);
        if (H > maxH) { H = maxH; W = H * aspect; }
        var cx = pw / 2, cy = ph / 2 + c.hCenterShift;
        g.frame = [cy - H / 2, cx - W / 2, cy + H / 2, cx + W / 2];
        g.caption = [cy + H / 2, cx - W / 2, cy + H / 2 + c.captionDepth, cx + W / 2];
        g.captionRotate = false;
    } else {
        var rAspect = imgH / imgW;                     // displayed aspect after rotation (> 1)
        var right = pw - c.edgeMin;
        var left = c.captionDepth;
        var W2 = right - left, H2 = W2 / rAspect;
        var cy2 = ph / 2 + c.vCenterShift;
        var maxH2 = c.vCaptionLength;
        if (H2 > maxH2) { H2 = maxH2; W2 = H2 * rAspect; }
        var cx2 = (left + right) / 2;
        g.frame = [cy2 - H2 / 2, cx2 - W2 / 2, cy2 + H2 / 2, cx2 + W2 / 2];
        // unrotated caption frame (length x depth) centred on the strip at the left page edge, then rotated
        var ccx = c.captionDepth / 2, half = c.vCaptionLength / 2, d = c.captionDepth / 2;
        g.caption = [cy2 - d, ccx - half, cy2 + d, ccx + half];
        g.captionRotate = true;
    }
    return g;
}

// Multi-photo pages use the same area as a full-width horizontal single (hole-punch room on top, caption
// underneath in the same place). 4-up: four equal boxes. 3-up: one tall box down one side (job.page.side)
// and two equal horizontal boxes stacked on the other side. Boxes are separated by layout.gutter.
function multiBoxes(c, pw, ph, layout, side) {
    var W = c.hFrameWidth, H = W / 1.5;
    var maxH = 2 * (ph / 2 - c.edgeMin - c.captionDepth);
    if (H > maxH) { H = maxH; W = H * 1.5; }
    var cx = pw / 2, cy = ph / 2 + c.hCenterShift;
    var x0 = cx - W / 2, x1 = cx + W / 2, y0 = cy - H / 2, y1 = cy + H / 2;
    var g = c.gutter || 9, cw = (W - g) / 2, ch = (H - g) / 2;
    var boxes;
    if (layout === "4up") {
        boxes = [[y0, x0, y0 + ch, x0 + cw], [y0, x1 - cw, y0 + ch, x1],
                 [y1 - ch, x0, y1, x0 + cw], [y1 - ch, x1 - cw, y1, x1]];
    } else if (side === "right") {           // [tall, top, bottom]
        boxes = [[y0, x1 - cw, y1, x1], [y0, x0, y0 + ch, x0 + cw], [y1 - ch, x0, y1, x0 + cw]];
    } else {
        boxes = [[y0, x0, y1, x0 + cw], [y0, x1 - cw, y0 + ch, x1], [y1 - ch, x1 - cw, y1, x1]];
    }
    return { boxes: boxes, caption: [y1, x0, y1 + c.captionDepth, x1] };
}

function graphicFrame(doc, page, layer, bounds) {
    var rect = page.rectangles.add({ geometricBounds: bounds });
    rect.itemLayer = layer;
    try { rect.appliedObjectStyle = doc.objectStyles.itemByName("[Normal Graphics Frame]"); } catch (e1) {}
    rect.strokeWeight = 0;
    rect.strokeColor = doc.swatches.itemByName("None");
    rect.fillColor = doc.swatches.itemByName("None");
    return rect;
}

// Places the photos of a 4-up / 3-up page. job.page.photos: [{id, path}] in arrival order (auto: a
// vertical goes in the 3-up tall box) or job.page.slots: [{id, path} | null] one per box (as arranged).
function buildMulti(doc, page, layer, job, pw, ph) {
    var pg = job.page, geo = multiBoxes(job.layout, pw, ph, pg.layout, pg.side);
    var n = geo.boxes.length, input = pg.auto ? pg.photos : pg.slots, placed = [], i;
    R.orientations = {};
    for (i = 0; i < input.length; i++) {
        if (!input[i]) { placed.push(null); continue; }
        var rect = graphicFrame(doc, page, layer, [0, 0, 100, 100]);
        var img = rect.place(File(input[i].path))[0];
        var gb = img.geometricBounds;
        var vertical = (gb[2] - gb[0]) > (gb[3] - gb[1]) * 1.0005;
        R.orientations[input[i].id] = vertical ? "vertical" : "horizontal";
        placed.push({ id: input[i].id, path: input[i].path, rect: rect, vertical: vertical });
    }
    var slots = [];
    if (pg.auto) {
        var items = [];
        for (i = 0; i < placed.length; i++) if (placed[i]) items.push(placed[i]);
        if (pg.layout === "3up") {
            var V = [], Hz = [], tall = null;
            for (i = 0; i < items.length; i++) (items[i].vertical ? V : Hz).push(items[i]);
            if (V.length) tall = V.shift();
            else if (Hz.length > 2) tall = Hz.splice(2, 1)[0];
            var rest = Hz.concat(V);
            slots = [tall, rest[0] || null, rest[1] || null];
        } else {
            for (i = 0; i < n; i++) slots.push(items[i] || null);
        }
    } else {
        for (i = 0; i < n; i++) slots.push(placed[i] || null);
    }
    R.slots = [];
    for (i = 0; i < n; i++) {
        var it = slots[i];
        if (it) {
            it.rect.geometricBounds = geo.boxes[i];
            it.rect.fit(FitOptions.FILL_PROPORTIONALLY);
            it.rect.fit(FitOptions.CENTER_CONTENT);
            it.rect.label = it.path;
            R.slots.push(it.id);
        } else {
            graphicFrame(doc, page, layer, geo.boxes[i]);      // empty box, ready to fill in InDesign
            R.slots.push("");
        }
    }
    for (i = 0; i < placed.length; i++) {                     // photos that didn't fit any box
        var used = false;
        for (var k = 0; k < slots.length; k++) if (slots[k] === placed[i]) used = true;
        if (placed[i] && !used) { placed[i].rect.remove(); L("More photos than boxes; one was left out"); }
    }
    return geo;
}

function makePage(job) {
    var doc = app.open(File(job.base_template), false);
    try {
        var vp = doc.viewPreferences;
        var oldOrigin = vp.rulerOrigin, oldZero = doc.zeroPoint;
        vp.rulerOrigin = RulerOrigin.PAGE_ORIGIN;
        doc.zeroPoint = [0, 0];

        var page = doc.pages[0];
        var pb = page.bounds; // [y1, x1, y2, x2]
        var pw = pb[3] - pb[1], ph = pb[2] - pb[0];
        var layer = doc.layers.itemByName("Layer 1");
        if (!layer.isValid) layer = doc.layers[0];
        if (layer.locked) layer.locked = false;
        doc.activeLayer = layer;

        var center = findStyle(doc, "Center Labels", true);

        if (job.page && job.page.layout !== "single") {
            var geo = buildMulti(doc, page, layer, job, pw, ph);
            var mtf = page.textFrames.add({ geometricBounds: geo.caption });
            mtf.itemLayer = layer;
            try { mtf.appliedObjectStyle = doc.objectStyles.itemByName("[Normal Text Frame]"); } catch (e5) {}
            setText(mtf, job.caption, center);
            if (mtf.overflows) L("Warning: caption is too long for its frame");
            R.orientation = job.page.layout;
        } else {
        // 1. place image into a scratch frame to learn how InDesign sees it (respects any EXIF rotation)
        var rect = page.rectangles.add({ geometricBounds: [0, 0, 100, 100] });
        rect.itemLayer = layer;
        try { rect.appliedObjectStyle = doc.objectStyles.itemByName("[Normal Graphics Frame]"); } catch (e1) {}
        rect.strokeWeight = 0;
        rect.strokeColor = doc.swatches.itemByName("None");
        rect.fillColor = doc.swatches.itemByName("None");
        var placed = rect.place(File(job.image))[0];
        var gb = placed.geometricBounds;
        var iw = gb[3] - gb[1], ih = gb[2] - gb[0];
        if (iw <= 0 || ih <= 0) throw new Error("Placed image has no size");

        var g = layoutFor(job.layout, pw, ph, iw, ih);
        R.orientation = g.portrait ? "vertical" : "horizontal";

        rect.geometricBounds = g.frame;
        if (g.portrait) rotateCW90(placed);
        rect.fit(FitOptions.PROPORTIONALLY);
        rect.fit(FitOptions.CENTER_CONTENT);
        rect.label = job.image;

        // 2. caption = full filename
        var tf = page.textFrames.add({ geometricBounds: g.caption });
        tf.itemLayer = layer;
        try { tf.appliedObjectStyle = doc.objectStyles.itemByName("[Normal Text Frame]"); } catch (e2) {}
        setText(tf, job.caption, center);
        if (g.captionRotate) rotateCW90(tf);
        if (tf.overflows) L("Warning: caption is too long for its frame");
        }

        vp.rulerOrigin = oldOrigin;
        try { doc.zeroPoint = oldZero; } catch (e3) {}

        exportBoth(doc, job);
        if (job.binder) {
            // The PDF above is already safe; a binder problem is reported separately, not as a failure.
            try {
                if (addToBinder(doc, job.binder)) doc = null;   // this page became the new binder: keep it open
            } catch (be) {
                R.binder_error = String(be);
                R.binder_code = R.code || "";
                R.code = "";
            }
        }
    } finally {
        try { if (doc) doc.close(SaveOptions.NO); } catch (e4) {}
    }
}

// ---------------------------------------------------------------- binder
var LABEL = "bd_id";

function samePath(a, b) {
    try { return File(a).fsName === File(b).fsName; } catch (e) { return false; }
}

function findOpen(path) {
    for (var i = 0; i < app.documents.length; i++) {
        var d = app.documents[i];
        try { if (d.saved && samePath(d.fullName.fsName, path)) return d; } catch (e) {}
    }
    return null;
}

function userHasIt(d) {   // our own binder is open without a window; a window means the user has it
    try { return d.windows.length > 0; } catch (e) { return false; }
}

function openBinder(path, force) {
    var d = findOpen(path);
    if (d && userHasIt(d)) {
        if (!force) {
            R.code = "BUSY";
            throw new Error("The binder is open in InDesign. Save and close it there first.");
        }
        d.close(SaveOptions.YES);   // the user's changes are saved, not lost
        d = null;
    }
    if (d) return d;
    var f = File(path);
    if (!f.exists) throw new Error("Binder file not found: " + path);
    return app.open(f, false);
}

function pageId(sp) {
    try { return sp.pages[0].extractLabel(LABEL); } catch (e) { return ""; }
}

function setId(sp, id) {
    sp.pages[0].insertLabel(LABEL, id);
}

function spreadById(d, id) {
    for (var i = 0; i < d.spreads.length; i++) if (pageId(d.spreads[i]) === id) return d.spreads[i];
    return null;
}

function newExtraId() {
    return "x" + new Date().getTime().toString(36) + Math.floor(Math.random() * 1000000).toString(36);
}

// Page ids in document order. Pages the user added (no id) or duplicated (same id twice) get their own
// "x..." id so they can be sequenced too.
function listIds(d) {
    var ids = [], seen = {}, changed = false;
    for (var i = 0; i < d.spreads.length; i++) {
        var sp = d.spreads[i], id = pageId(sp);
        if (!id || seen[id]) { id = newExtraId(); setId(sp, id); changed = true; }
        seen[id] = true;
        ids.push(id);
    }
    return { ids: ids, changed: changed };
}

// Puts the single page of `scratch` into the binder. Returns true when the scratch document itself
// became the binder (first page), so the caller must not close it.
function addToBinder(scratch, b) {
    var f = File(b.path);
    if (!f.exists && !findOpen(b.path)) {
        setId(scratch.spreads[0], b.id);
        scratch.save(f);
        R.binderIds = [b.id];
        if (b.close_after) scratch.close(SaveOptions.NO);
        return true;
    }
    var d = openBinder(b.path, b.force);
    var src = scratch.spreads[0];
    // The new page goes right after the anchor page (b.at_id; by default the page with the same id), then
    // the pages it supersedes (b.remove_ids; by default the old copy of itself) are removed. Making a 4-up
    // from four singles: anchor = first single, remove = all four. Without an anchor it goes at the end.
    var anchorId = (b.at_id === undefined || b.at_id === null) ? b.id : b.at_id;
    var removes = b.remove_ids ? b.remove_ids : [b.id];
    var anchor = anchorId ? spreadById(d, anchorId) : null;
    if (!anchor && (b.expect_anchor || b.mode === "replace")) {
        L("The page this replaces was no longer in the binder - added at the end");
        R.appended = true;
    }
    var ns = src.duplicate(LocationOptions.AFTER, anchor || d.spreads.lastItem());
    setId(ns, b.id);
    var gone = [];
    for (var ri = 0; ri < removes.length; ri++) {
        for (var si = 0; si < d.spreads.length; si++) {
            var sp = d.spreads[si];
            if (sp.id !== ns.id && pageId(sp) === removes[ri]) gone.push(sp);
        }
    }
    for (var gi = 0; gi < gone.length; gi++) gone[gi].remove();
    R.binderIds = listIds(d).ids;
    d.save();
    if (b.close_after) d.close(SaveOptions.NO);
    return false;
}

function exportPdfOf(d, pdf, idml, preset) {
    var p = app.pdfExportPresets.itemByName(preset);
    if (!p.isValid) throw new Error("PDF preset not found in InDesign: " + preset);
    app.pdfExportPreferences.pageRange = PageRange.ALL_PAGES;
    try { app.pdfExportPreferences.viewPDF = false; } catch (e) {}
    if (pdf) d.exportFile(ExportFormat.PDF_TYPE, File(pdf), false, p);
    if (idml) d.exportFile(ExportFormat.INDESIGN_MARKUP, File(idml));
}

// What a page looks like, as text: every frame, picture (its crop = its bounds inside the frame), link and
// text on it. Two prints differ when the page was changed in InDesign (moved, cropped, relinked, retyped).
function r1(n) { return Math.round(n * 10) / 10; }
function pagePrint(sp) {
    var out = [];
    var items = sp.allPageItems;
    for (var i = 0; i < items.length; i++) {
        var it = items[i], s = "";
        try { s += it.constructor.name; } catch (e0) {}
        try { var g = it.geometricBounds; s += "@" + r1(g[0]) + "," + r1(g[1]) + "," + r1(g[2]) + "," + r1(g[3]); } catch (e1) {}
        try { s += "r" + r1(it.absoluteRotationAngle); } catch (e2) {}
        try { s += "s" + r1(it.absoluteHorizontalScale) + "x" + r1(it.absoluteVerticalScale); } catch (e3) {}
        try { if (it.itemLink && it.itemLink.isValid) s += "L" + it.itemLink.filePath; } catch (e4) {}
        try { if (it.constructor.name === "TextFrame") s += "T" + String(it.contents); } catch (e5) {}
        try { s += "v" + it.visible; } catch (e6) {}
        out.push(s);
    }
    try { out.push("P" + sp.pages.length); } catch (e7) {}
    return out.join("|");
}
function pagePrints(d) {
    var p = {};
    for (var i = 0; i < d.spreads.length; i++) { var id = pageId(d.spreads[i]); if (id) p[id] = pagePrint(d.spreads[i]); }
    return p;
}

function binderSync(job) {
    var d = openBinder(job.path, job.force);
    var r = listIds(d);
    if (r.changed || d.modified) d.save();
    R.binderIds = r.ids;
    R.prints = pagePrints(d);
    R.pages = d.pages.length;
    if (job.close_after) d.close(SaveOptions.NO);
}

// Each page asked for, on its own PDF (the binder's own pages, as they are now): job.pages = [{id, pdf}].
function binderPages(job) {
    var p = app.pdfExportPresets.itemByName(job.preset);
    if (!p.isValid) throw new Error("PDF preset not found in InDesign: " + job.preset);
    var d = openBinder(job.path, job.force);
    listIds(d);
    try { app.pdfExportPreferences.viewPDF = false; } catch (e) {}
    R.made = [];
    for (var i = 0; i < job.pages.length; i++) {
        var sp = spreadById(d, job.pages[i].id);
        if (!sp) { L("A page to export is no longer in the binder"); continue; }
        var first = sp.pages[0].documentOffset + 1, last = sp.pages[sp.pages.length - 1].documentOffset + 1;
        app.pdfExportPreferences.pageRange = first === last ? "+" + first : "+" + first + "-+" + last;
        d.exportFile(ExportFormat.PDF_TYPE, File(job.pages[i].pdf), false, p);
        R.made.push(job.pages[i].id);
    }
    app.pdfExportPreferences.pageRange = PageRange.ALL_PAGES;
    if (d.modified) d.save();
    R.binderIds = listIds(d).ids;
    if (job.close_after) d.close(SaveOptions.NO);
}

// alpha.73: a new version of a photo on a binder page - the picture(s) linked to it on that page are
// relinked to job.image (frame, crop and anything changed in InDesign stay), then the page alone is exported
// to job.pdf. R.relinked = how many pictures were relinked (0: not found, nothing exported).
function linkMatches(lk, job) {
    var fp = "";
    try { fp = String(lk.filePath); } catch (e0) {}
    var olds = job.old || [];
    for (var i = 0; i < olds.length; i++) if (olds[i] && fp && samePath(fp, olds[i])) return true;
    try { if (job.link_name && String(lk.name).toLowerCase() === String(job.link_name).toLowerCase()) return true; } catch (e1) {}
    return false;
}
function binderRelink(job) {
    var d = openBinder(job.path, job.force);
    listIds(d);
    var sp = spreadById(d, job.page_id);
    R.relinked = 0;
    if (!sp) { R.binderIds = listIds(d).ids; if (job.close_after) d.close(SaveOptions.NO); return; }
    var gs = sp.allGraphics, f = File(job.image);
    if (!f.exists) throw new Error("The new version of the photo is missing");
    for (var i = 0; i < gs.length; i++) {
        var lk = null;
        try { lk = gs[i].itemLink; } catch (e) {}
        if (!lk || !lk.isValid || !linkMatches(lk, job)) continue;
        lk.relink(f);
        try { lk = gs[i].itemLink; if (lk.status === LinkStatus.LINK_OUT_OF_DATE) lk.update(); } catch (e2) {}
        try { gs[i].parent.label = job.image; } catch (e3) {}
        R.relinked++;
    }
    if (R.relinked > 0) {
        d.save();
        if (job.pdf) {
            var p = app.pdfExportPresets.itemByName(job.preset);
            if (!p.isValid) throw new Error("PDF preset not found in InDesign: " + job.preset);
            try { app.pdfExportPreferences.viewPDF = false; } catch (e4) {}
            var first = sp.pages[0].documentOffset + 1, last = sp.pages[sp.pages.length - 1].documentOffset + 1;
            app.pdfExportPreferences.pageRange = first === last ? "+" + first : "+" + first + "-+" + last;
            d.exportFile(ExportFormat.PDF_TYPE, File(job.pdf), false, p);
            app.pdfExportPreferences.pageRange = PageRange.ALL_PAGES;
        }
    }
    R.binderIds = listIds(d).ids;
    if (job.close_after) d.close(SaveOptions.NO);
}

// alpha.75: pages deleted in BinderDrop's Editing tab - their spreads are removed from the binder (a binder
// keeps at least one page).
function binderDelete(job) {
    var d = openBinder(job.path, job.force);
    listIds(d);
    var gone = [];
    for (var i = 0; i < job.ids.length; i++) { var sp = spreadById(d, job.ids[i]); if (sp) gone.push(sp); }
    if (gone.length >= d.spreads.length) {
        if (job.close_after) d.close(SaveOptions.NO);
        throw new Error("A binder keeps at least one page - close the binder instead");
    }
    for (var j = 0; j < gone.length; j++) gone[j].remove();
    R.binderIds = listIds(d).ids;
    d.save();
    if (job.close_after) d.close(SaveOptions.NO);
}

function binderReorder(job) {
    var d = openBinder(job.path, job.force);
    listIds(d);
    var prev = null;
    for (var i = 0; i < job.ids.length; i++) {
        var sp = spreadById(d, job.ids[i]);
        if (!sp) continue;
        if (prev === null) {
            if (d.spreads[0].id !== sp.id) sp.move(LocationOptions.BEFORE, d.spreads[0]);
        } else if (sp.id !== prev.id) {
            sp.move(LocationOptions.AFTER, prev);
        }
        prev = sp;
    }
    R.binderIds = listIds(d).ids;
    d.save();
    if (job.pdf || job.idml) exportPdfOf(d, job.pdf, job.idml, job.preset);
    if (job.close_after) d.close(SaveOptions.NO);
}

function binderExport(job) {
    var d = openBinder(job.path, job.force);
    var r = listIds(d);
    if (r.changed || d.modified) d.save();
    R.binderIds = r.ids;
    exportPdfOf(d, job.pdf, job.idml, job.preset);
    R.pages = d.pages.length;
    if (job.close_after) d.close(SaveOptions.NO);
}

function binderEdit(job) {
    var d = findOpen(job.path);
    // The pages' prints as they are now (what was changed is known when the binder comes back).
    if (!d || !userHasIt(d)) {
        var q = d ? d : app.open(File(job.path), false);
        var r = listIds(q);
        if (r.changed || q.modified) q.save();
        R.prints = pagePrints(q);
        R.binderIds = r.ids;
        q.close(SaveOptions.YES);
        d = null;
    }
    if (!d) d = app.open(File(job.path), true);
    // Straight to the page that was selected in BinderDrop (the first of several).
    if (job.page_id) {
        try {
            var sp = spreadById(d, job.page_id);
            if (sp) {
                var w = d.layoutWindows[0];
                w.activePage = sp.pages[0];
                try { w.zoom(ZoomOptions.FIT_SPREAD); } catch (ez) {}
                R.at_page = true;
            }
        } catch (eg) { L("Could not go to the selected page: " + eg); }
    }
    R.pages = d.pages.length;
}

function binderClose(job) {
    var d = findOpen(job.path);
    if (!d) return;
    if (userHasIt(d) && !job.force) {
        R.code = "BUSY";
        throw new Error("The binder is open in InDesign. Save and close it there first.");
    }
    d.close(SaveOptions.YES);
}

function binderStatus(job) {
    var d = findOpen(job.path);
    R.open = !!d;
    R.user = d ? userHasIt(d) : false;
    R.modified = d ? d.modified : false;
}

function exportBoth(doc, job) {
    var preset = app.pdfExportPresets.itemByName(job.preset);
    if (!preset.isValid) throw new Error("PDF preset not found in InDesign: " + job.preset);
    app.pdfExportPreferences.pageRange = PageRange.ALL_PAGES;
    try { app.pdfExportPreferences.viewPDF = false; } catch (e) {}
    if (job.pdf) doc.exportFile(ExportFormat.PDF_TYPE, File(job.pdf), false, preset);
    if (job.idml) doc.exportFile(ExportFormat.INDESIGN_MARKUP, File(job.idml));
    if (job.indd) doc.save(File(job.indd));   // after exports: Save As re-points the open document
}

function combine(job) {
    var files = job.files;
    if (!files.length) throw new Error("Nothing to combine");
    var base = app.open(File(files[0]), false);
    try {
        for (var i = 1; i < files.length; i++) {
            var f = File(files[i]);
            if (!f.exists) { L("Missing, skipped: " + files[i]); continue; }
            var d = app.open(f, false);
            try {
                for (var s = 0; s < d.spreads.length; s++) d.spreads[s].duplicate(LocationOptions.AT_END, base);
            } finally {
                d.close(SaveOptions.NO);
            }
        }
        R.pages = base.pages.length;
        exportBoth(base, job);
    } finally {
        try { base.close(SaveOptions.NO); } catch (e) {}
    }
}

// ---------------------------------------------------------------- leave InDesign as we found it
// Exporting changes InDesign-wide export settings (page range, "View PDF after Exporting"...). Every
// value is remembered before the job and put back afterwards, even if the job fails, so the user's own
// exports are unaffected.
function snapshotPrefs(obj) {
    var snap = {};
    if (!obj) return null;
    var props = null;
    try { props = obj.properties; } catch (e) { props = null; }
    if (!props) props = obj;
    for (var k in props) {
        if (k === "parent" || k === "properties" || k === "isValid" || k === "id" || k === "index") continue;
        try {
            var v = obj[k];
            if (typeof v === "function") continue;
            snap[k] = v;
        } catch (e2) {}
    }
    return snap;
}

function restorePrefs(obj, snap) {
    if (!obj || !snap) return;
    for (var pass = 0; pass < 2; pass++) {          // second pass: settings that depend on another one
        for (var k in snap) {
            if (!snap.hasOwnProperty(k)) continue;
            try { if (obj[k] !== snap[k]) obj[k] = snap[k]; } catch (e) {}
        }
    }
}

var job = null, oldLevel = null, oldUnit = null, pdfPrefs = null, idmlPrefs = null;
try {
    job = readJob();
    pdfPrefs = snapshotPrefs(app.pdfExportPreferences);
    try { idmlPrefs = snapshotPrefs(app.idmlExportPreferences); } catch (eI) { idmlPrefs = null; }
    oldLevel = app.scriptPreferences.userInteractionLevel;
    app.scriptPreferences.userInteractionLevel = UserInteractionLevels.NEVER_INTERACT;
    oldUnit = app.scriptPreferences.measurementUnit;
    app.scriptPreferences.measurementUnit = MeasurementUnits.POINTS;
    R.version = app.version;

    if (job.action === "ping") {
        R.presets = presetNames();
    } else if (job.action === "import_preset") {
        var before = presetNames();
        app.importFile(ExportPresetFormat.PDF_EXPORT_PRESETS_FORMAT, File(job.preset_file));
        var after = presetNames(), added = null;
        for (var i = 0; i < after.length; i++) if (!inList(before, after[i])) { added = after[i]; break; }
        if (!added && app.pdfExportPresets.itemByName(job.guess_name).isValid) added = job.guess_name;
        if (!added) throw new Error("InDesign did not report a new preset after import");
        R.preset = added;
        R.presets = after;
    } else if (job.action === "make") {
        makePage(job);
    } else if (job.action === "combine") {
        combine(job);
    } else if (job.action === "binder_sync") {
        binderSync(job);
    } else if (job.action === "binder_reorder") {
        binderReorder(job);
    } else if (job.action === "binder_export") {
        binderExport(job);
    } else if (job.action === "binder_edit") {
        binderEdit(job);
    } else if (job.action === "binder_close") {
        binderClose(job);
    } else if (job.action === "binder_status") {
        binderStatus(job);
    } else if (job.action === "binder_pages") {
        binderPages(job);
    } else if (job.action === "binder_delete") {
        binderDelete(job);
    } else if (job.action === "binder_relink") {
        binderRelink(job);
    } else {
        throw new Error("Unknown action " + job.action);
    }
    R.ok = true;
} catch (err) {
    R.ok = false;
    R.error = String(err) + (err.line ? " (engine line " + err.line + ")" : "");
} finally {
    try { if (oldLevel !== null) app.scriptPreferences.userInteractionLevel = oldLevel; } catch (e5) {}
    try { if (oldUnit !== null) app.scriptPreferences.measurementUnit = oldUnit; } catch (e6) {}
    try { restorePrefs(app.pdfExportPreferences, pdfPrefs); } catch (e8) {}
    try { if (idmlPrefs) restorePrefs(app.idmlExportPreferences, idmlPrefs); } catch (e9) {}
    try { if (job && job.result) writeResult(job.result); } catch (e7) {}
}
