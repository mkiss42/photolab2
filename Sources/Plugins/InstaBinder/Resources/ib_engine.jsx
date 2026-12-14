// InstaBinder - InDesign engine (ExtendScript, ES3 only: no JSON, no indexOf, no trim).
// The plugin prepends  var JOB = {...};  and reads the result as the script's value (the last line, ser(R)).
// Actions: ping | preset_info | import_preset | export
// InstaBinder works out every frame (docs/INSTABINDER.md: one geometry, in Swift); this script only places:
// picture frames at the bounds given, pictures fitted or filling them (turned clockwise where asked), the
// caption frame with its paragraphs and fonts. It never writes over a file: every output must not exist yet.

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

function presetNames() {
    var n = [], ps = app.pdfExportPresets;
    for (var i = 0; i < ps.length; i++) n.push(ps[i].name);
    return n;
}

function inList(list, s) {
    for (var i = 0; i < list.length; i++) if (list[i] === s) return true;
    return false;
}

function rotateCW90(item) {
    // counterclockwiseRotationAngle -90 == 90 degrees clockwise (as BinderDrop's verticals)
    item.transform(CoordinateSpaces.PASTEBOARD_COORDINATES, AnchorPoint.CENTER_ANCHOR,
        app.transformationMatrices.add({ counterclockwiseRotationAngle: -90 }));
}

function plainFrame(doc, item, isText) {
    try { item.appliedObjectStyle = doc.objectStyles.itemByName(isText ? "[Normal Text Frame]" : "[Normal Graphics Frame]"); } catch (e) {}
    item.strokeWeight = 0;
    try { item.strokeColor = doc.swatches.itemByName("None"); } catch (e2) {}
    try { item.fillColor = doc.swatches.itemByName("None"); } catch (e3) {}
}

// The font of a family in a style (Regular / Bold / Italic / Bold Italic), by the names fonts use for them.
var STYLE_NAMES = {
    regular: ["Regular", "Roman", "Book", "Normal", "Medium", "Plain"],
    bold: ["Bold", "Semibold", "Black", "Heavy"],
    italic: ["Italic", "It", "Oblique", "Regular Italic", "Book Italic"],
    boldItalic: ["Bold Italic", "BoldIt", "Bold Oblique", "Semibold Italic", "Black Italic"]
};

function fontFor(family, style) {
    var names = STYLE_NAMES[style] || STYLE_NAMES.regular;
    for (var i = 0; i < names.length; i++) {
        var f = app.fonts.itemByName(family + "\t" + names[i]);
        if (f.isValid) return { family: family, style: names[i], ok: true };
    }
    return { family: family, style: names[0], ok: false };
}

var missingFonts = [];

function styleRange(range, run) {
    var f = fontFor(run.family, run.style);
    if (!f.ok) {
        var key = run.family + " " + run.style;
        if (!inList(missingFonts, key)) { missingFonts.push(key); L("Font not found in InDesign: " + key); }
    }
    try { range.appliedFont = f.family; } catch (e1) {}
    try { range.fontStyle = f.style; } catch (e2) {}
    try { range.pointSize = run.size; } catch (e3) {}
}

function justification(a) {
    if (a === "left") return Justification.LEFT_ALIGN;
    if (a === "right") return Justification.RIGHT_ALIGN;
    return Justification.CENTER_ALIGN;
}

function centerStyle(doc) {
    var s = doc.paragraphStyles.itemByName("Center Labels");
    if (s.isValid) return s;
    return doc.paragraphStyles.add({ name: "Center Labels", justification: Justification.CENTER_ALIGN });
}

// cap: {bounds [y1,x1,y2,x2] as shown, rotated, paragraphs: [{align, runs: [{text, family, style, size}]}]}
function placeCaption(doc, page, layer, cap) {
    if (!cap || !cap.paragraphs || cap.paragraphs.length === 0) return;
    var b = cap.bounds;
    if (cap.rotated) {
        // made as a horizontal strip around the same centre, then turned clockwise onto the left edge
        var cy = (b[0] + b[2]) / 2, cx = (b[1] + b[3]) / 2, h = b[2] - b[0], w = b[3] - b[1];
        b = [cy - w / 2, cx - h / 2, cy + w / 2, cx + h / 2];
    }
    var tf = page.textFrames.add({ geometricBounds: b });
    tf.itemLayer = layer;
    plainFrame(doc, tf, true);
    tf.textFramePreferences.insetSpacing = [2, 2, 2, 2];
    tf.textFramePreferences.firstBaselineOffset = FirstBaseline.LEADING_OFFSET;
    fillText(doc, tf, cap.paragraphs);
    if (cap.rotated) rotateCW90(tf);
    if (tf.overflows) L("A caption is too long for its frame (page " + (page.documentOffset + 1) + ")");
}

// A text frame's text: paragraphs (alignment) of runs (family, style, size); [] empties it.
function fillText(doc, tf, paragraphs) {
    if (!paragraphs || paragraphs.length === 0) { tf.contents = ""; return; }
    var cap = { paragraphs: paragraphs };
    var text = "";
    for (var i = 0; i < cap.paragraphs.length; i++) {
        if (i > 0) text += "\r";
        var runs = cap.paragraphs[i].runs;
        for (var j = 0; j < runs.length; j++) text += runs[j].text;
    }
    tf.contents = text;
    var story = tf.parentStory;
    story.texts[0].appliedParagraphStyle = centerStyle(doc);
    try { story.texts[0].clearOverrides(OverrideType.ALL); } catch (e) {}
    var at = 0;
    for (var p = 0; p < cap.paragraphs.length; p++) {
        if (p > 0) at += 1;                          // the paragraph return
        var para = cap.paragraphs[p];
        var paraStart = at;
        for (var r = 0; r < para.runs.length; r++) {
            var t = para.runs[r].text;
            if (t.length > 0) {
                styleRange(story.characters.itemByRange(at, at + t.length - 1), para.runs[r]);
                at += t.length;
            }
        }
        try { story.characters.item(paraStart).paragraphs[0].justification = justification(para.align); } catch (e4) {}
    }
}

// alpha.117: InstaBinder's colours (placeholders, highlights) as RGB swatches of the document.
function ibColor(doc, name, rgb) {
    var nm = "InstaBinder " + name;
    var c = doc.colors.itemByName(nm);
    if (c.isValid) return c;
    return doc.colors.add({ name: nm, model: ColorModel.PROCESS, space: ColorSpace.RGB, colorValue: rgb });
}

// alpha.117: `text` as large as it fits in bounds [y1,x1,y2,x2] (the caption font in Bold, centred both ways),
// turned `quarters` clockwise with the picture; `outline`: a thin edge round the letters for contrast.
function fitText(doc, page, layer, bounds, text, family, rgb, colorName, outline, quarters) {
    if (!text) return null;
    var q = ((quarters || 0) % 4 + 4) % 4, b = bounds;
    if (q % 2 === 1) {
        var cy = (b[0] + b[2]) / 2, cx = (b[1] + b[3]) / 2, h = b[2] - b[0], w = b[3] - b[1];
        b = [cy - w / 2, cx - h / 2, cy + w / 2, cx + h / 2];
    }
    var tf = page.textFrames.add({ geometricBounds: b });
    tf.itemLayer = layer;
    plainFrame(doc, tf, true);
    var pad = Math.min(b[2] - b[0], b[3] - b[1]) * 0.06;
    tf.textFramePreferences.insetSpacing = [pad, pad, pad, pad];
    tf.textFramePreferences.verticalJustification = VerticalJustification.CENTER_ALIGN;
    tf.contents = text;
    var t = tf.parentStory.texts[0];
    t.appliedParagraphStyle = centerStyle(doc);
    try { t.clearOverrides(OverrideType.ALL); } catch (e0) {}
    try { t.hyphenation = false; } catch (e1) {}
    try { t.justification = Justification.CENTER_ALIGN; } catch (e2) {}
    styleRange(t, { family: family, style: "bold", size: 12 });
    try { t.fillColor = ibColor(doc, colorName + " text", rgb); } catch (e3) {}
    if (outline) {
        try { t.strokeColor = ibColor(doc, colorName + " edge", outline); t.strokeWeight = 1; } catch (e4) {}
    }
    var lo = 4, hi = Math.max(5, Math.min(600, Math.floor(b[2] - b[0])));
    while (hi - lo > 1) {
        var mid = Math.floor((lo + hi) / 2);
        t.pointSize = mid;
        try { t.leading = mid * 1.1; } catch (e5) {}
        if (tf.overflows) hi = mid; else lo = mid;
    }
    t.pointSize = lo;
    try { t.leading = lo * 1.1; } catch (e6) {}
    for (var r = 0; r < q; r++) rotateCW90(tf);
    return tf;
}

// alpha.117: a frame's marks: a placeholder (its colour and text), a highlight (a 25 % wash, a thick edge, its
// text) and a missing picture (left empty, noted). bounds: the frame as InstaBinder drew it.
function placeholderFill(doc, page, layer, item, fr, family) {
    var ph = fr.placeholder;
    try { item.fillColor = ibColor(doc, ph.color, ph.rgb); } catch (e) {}
    fitText(doc, page, layer, fr.bounds, ph.text, family, ph.textRGB, ph.color + " on", null, fr.quarters);
}

function highlightOver(doc, page, layer, fr, family) {
    var h = fr.highlight;
    if (!h) return;
    var c = ibColor(doc, h.color, h.rgb);
    var wash = page.rectangles.add({ geometricBounds: fr.bounds });
    wash.itemLayer = layer;
    plainFrame(doc, wash, false);
    wash.fillColor = c;
    try { wash.transparencySettings.blendingSettings.opacity = 25; } catch (e1) {}
    var edge = page.rectangles.add({ geometricBounds: fr.bounds });
    edge.itemLayer = layer;
    plainFrame(doc, edge, false);
    edge.strokeColor = c;
    edge.strokeWeight = 6;
    try { edge.strokeAlignment = StrokeAlignment.INSIDE_ALIGNMENT; } catch (e2) {}
    var b = fr.bounds;
    fitText(doc, page, layer, [b[0] + 8, b[1] + 8, b[2] - 8, b[3] - 8], h.text, family, h.rgb, h.color, h.outlineRGB, fr.quarters);
}

// A custom layout page (its spread brought in from the layout's IDML): pictures into the slots labelled
// "ib_slot" (turned, then the picture's bounds as InstaBinder drew it), captions into the frames labelled
// "ib_caption" (global / custom). Placeholder text is replaced (or emptied).
function placeCustom(doc, page, pg) {
    page.insertLabel("ib_id", pg.id || "");
    var items = page.allPageItems, slots = {}, gFrame = null, cFrame = null, nFrames = {};
    for (var k = 0; k < items.length; k++) {
        var it = items[k], lab = "", cl = "";
        try { lab = it.extractLabel("ib_slot"); } catch (e1) {}
        try { cl = it.extractLabel("ib_caption"); } catch (e2) {}
        if (lab !== "") slots[lab] = it;
        if (cl === "global") gFrame = it; else if (cl === "custom") cFrame = it;
        else if (cl.indexOf("custom") === 0) nFrames[cl.substring(6)] = it;       // "custom2" = custom caption 2
    }
    for (var i = 0; i < pg.frames.length; i++) {
        var fr = pg.frames[i], it2 = slots[String(fr.slot)];
        if (!it2) { L("A slot of the layout was not found (page " + (page.documentOffset + 1) + ")"); continue; }
        if (fr.placeholder) { placeholderFill(doc, page, it2.itemLayer, it2, fr, pg.family); continue; }
        var f = File(fr.image);
        if (fr.missing || !f.exists) { L("Missing, left empty: " + File.decode(File(fr.image).name) + " (page " + (page.documentOffset + 1) + ")"); highlightOver(doc, page, it2.itemLayer, fr, pg.family); continue; }
        var placed = it2.place(f)[0];
        var q = ((fr.quarters || 0) % 4 + 4) % 4;
        for (var r = 0; r < q; r++) rotateCW90(placed);
        try { placed.geometricBounds = fr.imageBounds; } catch (e3) { try { it2.fit(FitOptions.FILL_PROPORTIONALLY); it2.fit(FitOptions.CENTER_CONTENT); } catch (e4) {} }
        it2.label = fr.image;
        highlightOver(doc, page, it2.itemLayer, fr, pg.family);
    }
    if (gFrame) fillText(doc, gFrame, pg.captionGlobal);
    if (cFrame) fillText(doc, cFrame, pg.captionCustom);
    var nums = pg.numbered || [], done = {};
    for (var n = 0; n < nums.length; n++) {
        var nf = nFrames[String(nums[n].n)];
        if (nf) { fillText(doc, nf, nums[n].paragraphs); done[String(nums[n].n)] = true; }
    }
    for (var key in nFrames) if (nFrames.hasOwnProperty(key) && !done[key]) fillText(doc, nFrames[key], []);
}

// One page: frames [{bounds, imageBounds, image, quarters}], caption, id. The picture is turned, fitted into
// imageBounds (where the whole picture lies, as InstaBinder drew it), then the frame is set to its own bounds:
// the frame crops; the picture stays where it is.
function placePage(doc, page, layer, pg) {
    page.insertLabel("ib_id", pg.id || "");
    for (var i = 0; i < pg.frames.length; i++) {
        var fr = pg.frames[i];
        if (fr.placeholder) {
            var ph = page.rectangles.add({ geometricBounds: fr.bounds });
            ph.itemLayer = layer;
            plainFrame(doc, ph, false);
            placeholderFill(doc, page, layer, ph, fr, pg.family);
            highlightOver(doc, page, layer, fr, pg.family);
            continue;
        }
        var f = File(fr.image);
        if (fr.missing || !f.exists) {
            // exported anyway after the preflight: an empty frame where the picture goes
            var em = page.rectangles.add({ geometricBounds: fr.bounds });
            em.itemLayer = layer;
            plainFrame(doc, em, false);
            em.label = fr.image;
            L("Missing, left empty: " + File.decode(File(fr.image).name) + " (page " + (page.documentOffset + 1) + ")");
            highlightOver(doc, page, layer, fr, pg.family);
            continue;
        }
        // alpha.136 (user: an error about items leaving the canvas with a 2-up): a picture filled into a wide, short
        // frame reaches far above and below the page, past InDesign's pasteboard. The pasteboard is made large when
        // the document opens (roomyPasteboard); if InDesign still refuses, the picture fills its frame instead.
        var rect = null, wide = true;
        try { rect = page.rectangles.add({ geometricBounds: fr.imageBounds }); } catch (eB) { wide = false; }
        if (!wide) rect = page.rectangles.add({ geometricBounds: fr.bounds });
        rect.itemLayer = layer;
        plainFrame(doc, rect, false);
        var placed = rect.place(f)[0];
        var q = ((fr.quarters || 0) % 4 + 4) % 4;
        for (var k = 0; k < q; k++) rotateCW90(placed);
        if (wide) {
            rect.fit(FitOptions.PROPORTIONALLY);
            rect.fit(FitOptions.CENTER_CONTENT);
            try { rect.geometricBounds = fr.bounds; } catch (eC) { wide = false; }
        }
        if (!wide) {
            try { rect.geometricBounds = fr.bounds; } catch (eD) {}
            rect.fit(FitOptions.FILL_PROPORTIONALLY);
            rect.fit(FitOptions.CENTER_CONTENT);
            L("A picture reached past InDesign's pasteboard; it fills its frame, centred, instead of its crop (page " + (page.documentOffset + 1) + ")");
        }
        rect.label = fr.image;
        highlightOver(doc, page, layer, fr, pg.family);
    }
    placeCaption(doc, page, layer, pg.caption);
    // alpha.128: a caption under each picture
    var sc = pg.shotCaptions || [];
    for (var si = 0; si < sc.length; si++) placeCaption(doc, page, layer, sc[si]);
}

function checkFree(paths) {
    for (var i = 0; i < paths.length; i++) {
        if (paths[i] && File(paths[i]).exists) { R.code = "EXISTS"; throw new Error("A file of that name is there already (nothing is written over): " + paths[i]); }
    }
}

// alpha.136: room around the page for pictures that reach past it (a fill into a wide frame): InDesign's
// pasteboard is only an inch above and below by default. The largest margins InDesign accepts are tried first.
function roomyPasteboard(doc) {
    var tries = [["100in", "100in"], ["50in", "50in"], ["20in", "20in"], ["10in", "10in"]];
    for (var i = 0; i < tries.length; i++) {
        try { doc.pasteboardPreferences.pasteboardMargins = tries[i]; return; } catch (e) {}
    }
}

// job: template, pages [...], indd, idml, pdf, pdfPreset, view, viewPreset, binder (InstaBinder's own JSON text)
function exportBinder(job) {
    checkFree([job.indd, job.idml, job.pdf, job.view]);
    var preset = null, viewPreset = null;
    if (job.pdf) { preset = app.pdfExportPresets.itemByName(job.pdfPreset); if (!preset.isValid) throw new Error("PDF preset not found in InDesign: " + job.pdfPreset); }
    if (job.view) { viewPreset = app.pdfExportPresets.itemByName(job.viewPreset); if (!viewPreset.isValid) throw new Error("View PDF preset not found in InDesign: " + job.viewPreset); }
    var doc = app.open(File(job.template), false);
    try {
        var vp = doc.viewPreferences;
        vp.rulerOrigin = RulerOrigin.PAGE_ORIGIN;
        doc.zeroPoint = [0, 0];
        try { doc.documentPreferences.facingPages = false; } catch (eF) {}
        roomyPasteboard(doc);
        var layer = doc.layers.itemByName("Layer 1");
        if (!layer.isValid) layer = doc.layers[0];
        if (layer.locked) layer.locked = false;
        var first = doc.pages[0], usedFirst = false;
        for (var i = 0; i < job.pages.length; i++) {
            var pg = job.pages[i];
            if (pg.custom) {
                var lf = File(pg.custom.idml);
                if (!lf.exists) throw new Error("The custom layout \u201C" + pg.custom.name + "\u201D is not in this Mac's InstaBinder library");
                var lay = app.open(lf, false);
                try { lay.spreads[0].duplicate(LocationOptions.AFTER, doc.spreads[doc.spreads.length - 1]); } finally { try { lay.close(SaveOptions.NO); } catch (eL) {} }
                placeCustom(doc, doc.pages[doc.pages.length - 1], pg);
            } else if (i === 0) {
                usedFirst = true;
                placePage(doc, first, layer, pg);
            } else {
                placePage(doc, doc.pages.add(LocationOptions.AT_END), layer, pg);
            }
        }
        if (!usedFirst && doc.pages.length > 1) first.remove();
        if (job.binder) doc.insertLabel("instabinder", job.binder);
        app.pdfExportPreferences.pageRange = PageRange.ALL_PAGES;
        try { app.pdfExportPreferences.viewPDF = false; } catch (eV) {}
        R.made = [];
        if (job.pdf) { doc.exportFile(ExportFormat.PDF_TYPE, File(job.pdf), false, preset); R.made.push(job.pdf); }
        if (job.view) { doc.exportFile(ExportFormat.PDF_TYPE, File(job.view), false, viewPreset); R.made.push(job.view); }
        if (job.idml) { doc.exportFile(ExportFormat.INDESIGN_MARKUP, File(job.idml)); R.made.push(job.idml); }
        if (job.indd) { doc.save(File(job.indd)); R.made.push(job.indd); }   // last: Save As re-points the document
        R.pages = doc.pages.length;
    } finally {
        try { doc.close(SaveOptions.NO); } catch (eC) {}
    }
}

// Reads a binder: InstaBinder's own label if it has one, else every page's picture frames (their links:
// path, missing) and texts. A document the user has open is read as it is and left open; one opened here is
// closed without saving.
function readBinder(job) {
    var f = File(job.path);
    if (!f.exists) throw new Error("The file is not there: " + job.path);
    var doc = null, mine = false;
    for (var i = 0; i < app.documents.length; i++) {
        try { if (app.documents[i].saved && app.documents[i].fullName.fsName === f.fsName) { doc = app.documents[i]; break; } } catch (e0) {}
    }
    if (!doc) { doc = app.open(f, false); mine = true; }
    try {
        if (mine) { try { doc.viewPreferences.rulerOrigin = RulerOrigin.PAGE_ORIGIN; doc.zeroPoint = [0, 0]; } catch (eR) {} }
        var label = "";
        try { label = doc.extractLabel("instabinder"); } catch (eL) {}
        if (label) { R.label = label; return; }
        R.pages = [];
        for (var p = 0; p < doc.pages.length; p++) {
            var page = doc.pages[p], item = { frames: [], texts: [] };
            var items = page.allPageItems;
            for (var k = 0; k < items.length; k++) {
                var it = items[k];
                try {
                    var kind = it.constructor.name, gr = null;
                    if (kind === "Rectangle" || kind === "Polygon" || kind === "Oval") { try { gr = it.graphics; } catch (eG) { gr = null; } }
                    if (gr && gr.length > 0) {
                        var g = gr[0], link = null;
                        try { link = g.itemLink; } catch (eK) {}
                        if (!link) continue;
                        var path = "";
                        try { path = File(link.filePath).fsName; } catch (eP) { path = String(link.filePath); }
                        item.frames.push({ path: path, name: link.name, missing: link.status === LinkStatus.LINK_MISSING, bounds: it.geometricBounds });
                    } else if (kind === "TextFrame") {
                        if (it.contents) item.texts.push(String(it.contents));
                    }
                } catch (eI) {}
            }
            R.pages.push(item);
        }
    } finally {
        if (mine) { try { doc.close(SaveOptions.NO); } catch (eC) {} }
    }
}

// Imports the pages of a layout file into the custom layout library: for each page with at least one empty
// (non-text) frame - its slots - InDesign writes <id>.idml (the page alone; slots labelled ib_slot in reading
// order, caption frames ib_caption global / custom), <id>.jpg (a preview without the caption frames) and
// <id>.json (slots and caption boxes as [x, y, width, height] points). Nothing is written over.
function importLayouts(job) {
    var src = File(job.path);
    if (!src.exists) throw new Error("The file is not there: " + job.path);
    var base = File.decode(String(src.name)).replace(/\.(indd|idml)$/i, "");
    var probe = app.open(src, false), count = 0;
    try { count = probe.pages.length; } finally { try { probe.close(SaveOptions.NO); } catch (e0) {} }
    R.layouts = []; R.skipped = 0;
    var jp = snapshotPrefs(app.jpegExportPreferences);
    try {
        for (var p = 0; p < count; p++) {
            var id = job.prefix + "_" + (p + 1);
            var outs = [job.folder + "/" + id + ".idml", job.folder + "/" + id + ".jpg", job.folder + "/" + id + ".json"];
            checkFree(outs);
            var doc = app.open(src, false);
            try {
                doc.viewPreferences.rulerOrigin = RulerOrigin.PAGE_ORIGIN;
                doc.zeroPoint = [0, 0];
                for (var j = doc.pages.length - 1; j >= 0; j--) if (j !== p) doc.pages[j].remove();
                var page = doc.pages[0], pb = page.bounds;
                var items = page.allPageItems, slots = [], gCap = null, cCap = null, hide = [], numbered = [];
                for (var k = 0; k < items.length; k++) {
                    var it = items[k], kind = it.constructor.name;
                    if (kind === "TextFrame") {
                        var t = "", nm = "";
                        try { t = String(it.contents).replace(/^\s+|\s+$/g, "").toLowerCase(); } catch (eT) {}
                        try { nm = String(it.name || it.label || "").replace(/^\s+|\s+$/g, "").toLowerCase(); } catch (eN) {}
                        var mt = /^custom caption\s*(\d+)$/.exec(t) || /^custom caption\s*(\d+)$/.exec(nm);
                        if (mt && parseInt(mt[1], 10) >= 1 && parseInt(mt[1], 10) <= 20) {
                            // alpha.117: "custom caption 1", "custom caption 2"... each its own text on every page
                            it.insertLabel("ib_caption", "custom" + parseInt(mt[1], 10));
                            numbered.push({ n: parseInt(mt[1], 10), b: it.geometricBounds });
                            hide.push(it);
                        } else if (t === "custom caption" || nm === "custom caption") { it.insertLabel("ib_caption", "custom"); cCap = it.geometricBounds; hide.push(it); }
                        else if (t === "caption" || nm === "caption") { it.insertLabel("ib_caption", "global"); gCap = it.geometricBounds; hide.push(it); }
                    } else if (kind === "Rectangle" || kind === "Polygon" || kind === "Oval") {
                        var g = 0;
                        try { g = it.graphics.length; } catch (eG) {}
                        if (g === 0) slots.push(it);
                    }
                }
                if (slots.length === 0) { R.skipped++; continue; }
                slots.sort(function (a, b) {
                    var ab = a.geometricBounds, bb = b.geometricBounds;
                    if (Math.abs(ab[0] - bb[0]) > 12) return ab[0] - bb[0];
                    return ab[1] - bb[1];
                });
                var rects = [], shapes = [], paths = [];
                for (var s = 0; s < slots.length; s++) {
                    slots[s].insertLabel("ib_slot", String(s));
                    var gb = slots[s].geometricBounds;
                    rects.push([gb[1] - pb[1], gb[0] - pb[0], gb[3] - gb[1], gb[2] - gb[0]]);
                    var sk = slots[s].constructor.name, pts = [];
                    if (sk === "Polygon") {
                        // corners only (curves drawn straight on screen; InDesign keeps the real shape)
                        try {
                            var ep = slots[s].paths[0].entirePath;
                            for (var q = 0; q < ep.length; q++) {
                                var a = (ep[q].length === 3) ? ep[q][1] : ep[q];
                                pts.push([a[0] - pb[1], a[1] - pb[0]]);
                            }
                        } catch (eE) { pts = []; }
                    }
                    shapes.push(sk === "Oval" ? "oval" : (sk === "Polygon" && pts.length >= 3 ? "polygon" : "rect"));
                    paths.push(pts);
                }
                doc.exportFile(ExportFormat.INDESIGN_MARKUP, File(outs[0]));
                for (var h = 0; h < hide.length; h++) { try { hide[h].visible = false; } catch (eH) {} }
                app.jpegExportPreferences.jpegExportRange = ExportRangeOrAllPages.EXPORT_ALL;
                try { app.jpegExportPreferences.exportResolution = 96; } catch (eR) {}
                try { app.jpegExportPreferences.jpegQuality = JPEGOptionsQuality.MEDIUM; } catch (eQ) {}
                doc.exportFile(ExportFormat.JPG, File(outs[1]));
                var box = function (b) { return b ? [b[1] - pb[1], b[0] - pb[0], b[3] - b[1], b[2] - b[0]] : null; };
                var info = { id: id, name: count > 1 ? base + " " + (p + 1) : base, width: pb[3] - pb[1], height: pb[2] - pb[0],
                             slots: rects, shapes: shapes, paths: paths, caption: box(gCap), customCaption: box(cCap) };
                if (!info.caption) delete info.caption;
                if (!info.customCaption) delete info.customCaption;
                if (numbered.length > 0) {
                    var most = 0;
                    for (var u = 0; u < numbered.length; u++) most = Math.max(most, numbered[u].n);
                    info.numbered = [];
                    for (var v = 0; v < most; v++) info.numbered.push([0, 0, 0, 0]);
                    for (var w = 0; w < numbered.length; w++) info.numbered[numbered[w].n - 1] = box(numbered[w].b);
                }
                var jf = File(outs[2]);
                jf.encoding = "UTF-8";
                if (!jf.open("w")) throw new Error("The layout's description could not be written");
                jf.write(ser(info));
                jf.close();
                R.layouts.push(info);
            } finally {
                try { doc.close(SaveOptions.NO); } catch (eC) {}
            }
        }
    } finally {
        try { restorePrefs(app.jpegExportPreferences, jp); } catch (eP) {}
    }
}

function snapshotPrefs(obj) {
    var snap = {};
    for (var k in obj) {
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
    for (var pass = 0; pass < 2; pass++) {
        for (var k in snap) {
            if (!snap.hasOwnProperty(k)) continue;
            try { if (obj[k] !== snap[k]) obj[k] = snap[k]; } catch (e) {}
        }
    }
}

function presetInfo(name) {
    var p = app.pdfExportPresets.itemByName(name);
    if (!p.isValid) throw new Error("PDF preset not found in InDesign: " + name);
    var keys = ["acrobatCompatibility", "standardsCompliance", "colorBitmapSampling", "colorBitmapSamplingDPI", "colorBitmapCompression",
                "colorBitmapQuality", "grayscaleBitmapSamplingDPI", "monochromeBitmapSamplingDPI", "cropMarks", "bleedMarks",
                "useDocumentBleedWithPDF", "pdfColorSpace", "includeICCProfiles", "optimizePDF", "exportLayers", "generateThumbnails",
                "compressTextAndLineArt", "subsetFontsBelow", "description"];
    var out = {};
    for (var i = 0; i < keys.length; i++) {
        try { var v = p[keys[i]]; if (v !== undefined && v !== null) out[keys[i]] = String(v); } catch (e) {}
    }
    return out;
}

var job = null, oldLevel = null, oldUnit = null;
try {
    job = JOB;
    oldLevel = app.scriptPreferences.userInteractionLevel;
    app.scriptPreferences.userInteractionLevel = UserInteractionLevels.NEVER_INTERACT;
    oldUnit = app.scriptPreferences.measurementUnit;
    app.scriptPreferences.measurementUnit = MeasurementUnits.POINTS;
    R.version = app.version;
    if (job.action === "ping") {
        R.presets = presetNames();
    } else if (job.action === "preset_info") {
        R.info = presetInfo(job.preset);
    } else if (job.action === "import_preset") {
        var before = presetNames();
        app.importFile(ExportPresetFormat.PDF_EXPORT_PRESETS_FORMAT, File(job.preset_file));
        var after = presetNames(), added = null;
        for (var i = 0; i < after.length; i++) if (!inList(before, after[i])) { added = after[i]; break; }
        if (!added && app.pdfExportPresets.itemByName(job.guess_name).isValid) added = job.guess_name;
        if (!added) throw new Error("InDesign did not report a new preset after import");
        R.preset = added;
        R.presets = after;
    } else if (job.action === "import_layouts") {
        importLayouts(job);
    } else if (job.action === "read") {
        readBinder(job);
    } else if (job.action === "export") {
        exportBinder(job);
    } else if (job.action === "save_idml") {
        // alpha.166 (Live Binder, Make Combined Binder): the combined IDML InstaBinder joined from the pages'
        // own IDMLs, opened and saved as InDesign - no page is laid out again
        checkFree([job.indd]);
        var cdoc = app.open(File(job.idml), false);
        try {
            cdoc.save(File(job.indd));
            R.made = [job.indd];
            R.pages = cdoc.pages.length;
        } finally {
            try { cdoc.close(SaveOptions.NO); } catch (eS) {}
        }
    } else {
        throw new Error("Unknown action " + job.action);
    }
    R.missingFonts = missingFonts;
    R.ok = true;
} catch (err) {
    R.ok = false;
    R.error = String(err) + (err.line ? " (engine line " + err.line + ")" : "");
} finally {
    try { if (oldLevel !== null) app.scriptPreferences.userInteractionLevel = oldLevel; } catch (e5) {}
    try { if (oldUnit !== null) app.scriptPreferences.measurementUnit = oldUnit; } catch (e6) {}
}
