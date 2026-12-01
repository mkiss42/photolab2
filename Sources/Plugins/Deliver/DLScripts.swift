// DLScripts.swift - Deliver plugin (alpha.60): what Photoshop and Adobe DNG Converter are asked to do.
// Photoshop: one ExtendScript per picture (osascript "do javascript"), opening it as Photoshop opens it
// (a raw through Camera Raw with its own adjustments - the XMP sidecar or the DNG's), then colour space,
// bit depth, size (never enlarged), an action if the format has one, and Save As a copy. The source is
// never saved over: the document is closed without saving. Foundation only.

import Foundation

enum DLScripts {
    static let lib = """
    function cTID(s) { return charIDToTypeID(s); }
    function sTID(s) { return stringIDToTypeID(s); }
    function q(s) { return '"' + String(s).replace(/\\\\/g, '\\\\\\\\').replace(/"/g, '\\\\"').replace(/\\n/g, '\\\\n').replace(/\\r/g, '\\\\r') + '"'; }
    function ser(o) {
      if (o === null || o === undefined) return 'null';
      if (typeof o === 'number' || typeof o === 'boolean') return String(o);
      if (typeof o === 'string') return q(o);
      if (o instanceof Array) { var a = []; for (var i = 0; i < o.length; i++) a.push(ser(o[i])); return '[' + a.join(',') + ']'; }
      var b = []; for (var k in o) b.push(q(k) + ':' + ser(o[k])); return '{' + b.join(',') + '}';
    }
    """

    /// alpha.64 (user: "Stop needs to be able to stop even if mid processing a file"): one picture is three
    /// short Photoshop steps - open, adjust, save - so Stop can end it between them (and the step running
    /// is cut short); the half-done document is then closed without saving. The document is found again
    /// by its id, never by "the front document".
    static let deliverJS = """
    function dlBegin() {
      var S = {dialogs: app.displayDialogs, units: app.preferences.rulerUnits};
      app.displayDialogs = DialogModes.NO;
      app.preferences.rulerUnits = Units.PIXELS;
      return S;
    }
    function dlEnd(S) { app.displayDialogs = S.dialogs; app.preferences.rulerUnits = S.units; }
    function dlDoc(id) {
      for (var i = 0; i < app.documents.length; i++) { if (app.documents[i].id == id) { app.activeDocument = app.documents[i]; return app.documents[i]; } }
      throw new Error('The picture is no longer open in Photoshop.');
    }
    function dlOpen(J) {
      var R = {ok: false}, S = dlBegin();
      try {
        var f = new File(J.src);
        if (!f.exists) throw new Error('The picture can\\'t be found.');
        if (J.smart) {
          var d = new ActionDescriptor();
          d.putPath(cTID('null'), f);
          d.putBoolean(sTID('smartObject'), true);
          executeAction(cTID('Opn '), d, DialogModes.NO);
        } else {
          app.open(f);
        }
        var doc = app.activeDocument;
        R.id = doc.id;
        if (J.actionName) {
          try { app.doAction(J.actionName, J.actionSet); }
          catch (e) { throw new Error('The action "' + J.actionName + '" (set "' + J.actionSet + '") could not be played: ' + e.message); }
        }
        R.ok = true;
      } catch (e) { R.error = e.message ? e.message : String(e); }
      finally { dlEnd(S); }
      return ser(R);
    }
    function dlConvert(J, doc) {
      if (!J.color || doc.mode == DocumentMode.CMYK || doc.mode == DocumentMode.GRAYSCALE) return;
      if (J.flattenConvert) {
        // Edit > Convert to Profile with "Flatten Image to Preserve Appearance" ticked.
        var d = new ActionDescriptor(), r = new ActionReference();
        r.putEnumerated(cTID('Dcmn'), cTID('Ordn'), cTID('Trgt'));
        d.putReference(cTID('null'), r);
        d.putString(cTID('T   '), J.color);
        d.putEnumerated(cTID('Inte'), cTID('Inte'), cTID('Clrm'));
        d.putBoolean(cTID('MpBl'), true);
        d.putBoolean(cTID('Dthr'), true);
        d.putBoolean(cTID('Fltt'), true);
        executeAction(sTID('convertToProfile'), d, DialogModes.NO);
      } else {
        doc.convertProfile(J.color, Intent.RELATIVECOLORIMETRIC, true, true);
      }
    }
    function dlAdjust(J, id) {
      var R = {ok: false}, S = dlBegin();
      try {
        var doc = dlDoc(id);
        if (J.bits == 16) doc.bitsPerChannel = BitsPerChannelType.SIXTEEN;
        if (J.longSide > 0) {
          var w = doc.width.as('px'), h = doc.height.as('px');
          if (Math.max(w, h) > J.longSide) {
            if (w >= h) doc.resizeImage(UnitValue(J.longSide, 'px'), undefined, undefined, ResampleMethod.BICUBICSHARPER);
            else doc.resizeImage(undefined, UnitValue(J.longSide, 'px'), undefined, ResampleMethod.BICUBICSHARPER);
          }
        }
        dlConvert(J, doc);
        doc = dlDoc(id);
        if (J.flatten) doc.flatten();
        if (J.bits == 8) doc.bitsPerChannel = BitsPerChannelType.EIGHT;
        R.ok = true;
      } catch (e) { R.error = e.message ? e.message : String(e); }
      finally { dlEnd(S); }
      return ser(R);
    }
    function dlSave(J, id) {
      var R = {ok: false}, S = dlBegin(), doc = null;
      try {
        doc = dlDoc(id);
        var out = new File(J.out);
        if (out.exists) throw new Error('A file of that name appeared in the output folder; nothing was saved over it.');
        if (J.kind == 'jpg') {
          var o = new JPEGSaveOptions();
          o.quality = J.quality; o.embedColorProfile = true; o.formatOptions = FormatOptions.STANDARDBASELINE; o.matte = MatteType.NONE;
          doc.saveAs(out, o, true, Extension.LOWERCASE);
        } else {
          var p = new PhotoshopSaveOptions();
          p.embedColorProfile = true; p.layers = !J.flatten; p.alphaChannels = true; p.annotations = false; p.spotColors = true;
          doc.saveAs(out, p, true, Extension.LOWERCASE);
        }
        R.ok = true; R.width = doc.width.as('px'); R.height = doc.height.as('px'); R.bits = String(doc.bitsPerChannel);
        R.profile = (function () { try { return doc.colorProfileName; } catch (e) { return ''; } })();
      } catch (e) { R.error = e.message ? e.message : String(e); }
      finally {
        try { if (doc) doc.close(SaveOptions.DONOTSAVECHANGES); } catch (e) {}
        dlEnd(S);
      }
      return ser(R);
    }
    function dlClose(id) {
      try { for (var i = 0; i < app.documents.length; i++) { if (app.documents[i].id == id) { app.documents[i].close(SaveOptions.DONOTSAVECHANGES); break; } } } catch (e) {}
      return ser({ok: true});
    }
    """

    static let actionsJS = """
    function listActions() {
      var sets = [];
      for (var i = 1; ; i++) {
        var r = new ActionReference(); r.putIndex(cTID('ASet'), i);
        var d; try { d = executeActionGet(r); } catch (e) { break; }
        var set = {name: d.getString(cTID('Nm  ')), actions: []};
        var n = d.hasKey(cTID('NmbC')) ? d.getInteger(cTID('NmbC')) : 0;
        for (var j = 1; j <= n; j++) {
          var r2 = new ActionReference(); r2.putIndex(cTID('Actn'), j); r2.putIndex(cTID('ASet'), i);
          try { set.actions.push(executeActionGet(r2).getString(cTID('Nm  '))); } catch (e) {}
        }
        sets.push(set);
      }
      return ser({ok: true, version: app.version, sets: sets});
    }
    listActions();
    """

    static func profileName(_ colorSpace: String) -> String {
        switch colorSpace {
        case "sRGB": return "sRGB IEC61966-2.1"
        case "AdobeRGB": return "Adobe RGB (1998)"
        default: return ""
        }
    }

    /// JSON as plain ASCII (\uXXXX for everything else): safe inside a script and an AppleScript string.
    static func asciiJSON(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: []), let s = String(data: d, encoding: .utf8) else { return "{}" }
        var out = ""
        for u in s.utf16 { if u < 0x7f { out.unicodeScalars.append(UnicodeScalar(u)!) } else { out += String(format: "\\u%04x", Int(u)) } }
        return out
    }

    /// The job for one picture.
    static func job(_ f: DLFormat, source: String, target: String) -> DJ {
        return ["src": source, "out": target, "kind": f.kind.rawValue, "smart": f.kind == .psd && f.smartObject,
                "color": profileName(f.colorSpace), "bits": f.kind == .jpg ? 8 : f.bits, "longSide": f.longSide,
                "quality": f.quality, "flatten": f.kind == .jpg || (f.flatten && !f.smartObject),
                "flattenConvert": f.flattenOnConvert && f.colorSpace != "keep",
                "actionSet": f.actionName.isEmpty ? "" : f.actionSet, "actionName": f.actionName]
    }

    enum Step: String { case open = "dlOpen", adjust = "dlAdjust", save = "dlSave" }

    /// One step of one picture (`id`: the document id dlOpen answered).
    static func stepScript(_ step: Step, _ job: DJ, id: Int? = nil) -> String {
        let args = asciiJSON(job) + (id.map { ", \($0)" } ?? "")
        return lib + "\n" + deliverJS + "\n\(step.rawValue)(" + args + ");\n"
    }

    static func closeScript(id: Int) -> String {
        return lib + "\n" + deliverJS + "\ndlClose(\(id));\n"
    }

    static func actionsScript() -> String { return lib + "\n" + actionsJS }

    static func asStr(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The AppleScript that hands a script to Photoshop (the newest one, or the chosen application).
    static func appleScript(_ js: String, photoshop: String, timeout: Int) -> String {
        let target = photoshop.hasSuffix(".app") ? "application " + asStr(photoshop) : "application id \"com.adobe.Photoshop\""
        return "with timeout of \(timeout) seconds\ntell \(target)\ndo javascript \(asStr(js))\nend tell\nend timeout\n"
    }

    /// Adobe DNG Converter's arguments for one raw (written into `outDir` as `name`).
    static func dngArgs(_ f: DLFormat, source: String, outDir: String, name: String) -> [String] {
        var a = ["-c", "-cr" + f.compatibility, f.preview == "none" ? "-p0" : (f.preview == "medium" ? "-p1" : "-p2")]
        if f.fastLoad { a.append("-fl") }
        a += ["-d", outDir, "-o", name, source]
        return a
    }

    static let dngConverterPaths = ["/Applications/Adobe DNG Converter.app", (NSHomeDirectory() as NSString).appendingPathComponent("Applications/Adobe DNG Converter.app")]
    static let dngConverterExecutable = "Contents/MacOS/Adobe DNG Converter"

    /// Photoshop's answer: the JSON the script returned (osascript prints it), or an error.
    static func parse(_ out: String) -> DJ? {
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = t.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d, options: [])) as? DJ
    }
}
