// TurnoverFlow.swift - Turnover plugin (alpha.147, user): the guided workflow's rules and settings, apart from
// the window (TurnoverQCWindow+Flow). Platform-independent parts are tested in --selftest (T-TQC-20..).
//
//   1 drop the job (as before)  2 scan  3 fix  4 Job OK
//   5 Route to Elvis Collection (File Router's "Elvis Turnover" zone) or Manual Transfer (a folder you choose)
//   6 Turnover: the upload / the copy
//   7 Add to Ingest Dashboard? (the tracking board's ADD NEW, filled in Chrome; you check and Apply)  -> Done
//   8 Add to Basics Dashboard? (Shots in the Can [+ Photo Package] filled in Chrome; you Save)  -> Done
//   9 Archive Job: Prepare for Archive, then File Router's "Archive" zone  -> Done: the job folder gets "_LTO"
//   Cancel, at any point, leaves the workflow (what is done stays done).

import Foundation

/// What is sent for a turnover (Manual Transfer and Route to Elvis Collection).
enum TQCTransferScope: String {
    case selectsFiles = "selects-files"     // the files in 02 Selects, not its subfolders (user's default)
    case selectsAll = "selects-all"         // 02 Selects with its subfolders
    case wholeJob = "job"                   // the whole job folder

    var label: String {
        switch self {
        case .selectsFiles: return "The files in 02 Selects (not its subfolders)"
        case .selectsAll: return "02 Selects with its subfolders"
        case .wholeJob: return "The whole job folder"
        }
    }
    static let all: [TQCTransferScope] = [.selectsFiles, .selectsAll, .wholeJob]
}

/// Turnover's own workflow settings (this Mac, the plugin's preferences).
struct TQCFlowSettings {
    var elvisZone = "Elvis Turnover"
    var archiveZone = "Archive"
    var scope = TQCTransferScope.selectsFiles
    var basicsAddress = "http://127.0.0.1:8770"
    var lastManualFolder = ""

    static let keys = (elvis: "flowElvisZone", archive: "flowArchiveZone", scope: "flowTransferScope", basics: "flowBasicsAddress", manual: "flowLastManualFolder")

    static func load(_ d: UserDefaults = .standard) -> TQCFlowSettings {
        var s = TQCFlowSettings()
        if let v = d.string(forKey: keys.elvis), !TQC.strip(v).isEmpty { s.elvisZone = v }
        if let v = d.string(forKey: keys.archive), !TQC.strip(v).isEmpty { s.archiveZone = v }
        if let v = d.string(forKey: keys.scope), let sc = TQCTransferScope(rawValue: v) { s.scope = sc }
        if let v = d.string(forKey: keys.basics), TQCFlow.validAddress(v) { s.basicsAddress = v }
        s.lastManualFolder = d.string(forKey: keys.manual) ?? ""
        return s
    }

    func save(_ d: UserDefaults = .standard) {
        d.set(elvisZone, forKey: TQCFlowSettings.keys.elvis)
        d.set(archiveZone, forKey: TQCFlowSettings.keys.archive)
        d.set(scope.rawValue, forKey: TQCFlowSettings.keys.scope)
        d.set(basicsAddress, forKey: TQCFlowSettings.keys.basics)
        d.set(lastManualFolder, forKey: TQCFlowSettings.keys.manual)
    }
}

enum TQCFlow {
    /// The job folder's 02 Selects (the first folder named like it, right inside the job), or nil.
    static func selectsFolder(_ root: String, list: (String) -> [String]) -> String? {
        let names = list(root).filter { !$0.hasPrefix(".") }.sorted()
        if let exact = names.first(where: { $0 == TQCConfig.selectsFolder }) { return TQC.join(root, exact) }
        return names.first(where: { TQCPaperwork.isSelects($0) }).map { TQC.join(root, $0) }
    }

    /// alpha.158 (user): 02 Selects for Route to Elvis - its loose files and its subfolders (each with the number of
    /// files in it, at any depth; hidden ones not counted). nil when the job has no selects folder.
    struct SelectsContents {
        var folder: String
        var loose: [String]
        var subs: [(path: String, name: String, files: Int)]
    }

    static func selectsContents(_ root: String, list: (String) -> [String], isDir: (String) -> Bool) -> SelectsContents? {
        guard let sel = selectsFolder(root, list: list) else { return nil }
        let items = list(sel).filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var loose: [String] = [], subs: [(path: String, name: String, files: Int)] = []
        func count(_ dir: String, _ depth: Int) -> Int {
            if depth > 20 { return 0 }
            var n = 0
            for x in list(dir) where !x.hasPrefix(".") {
                let p = TQC.join(dir, x)
                n += isDir(p) ? count(p, depth + 1) : 1
            }
            return n
        }
        for x in items {
            let p = TQC.join(sel, x)
            if isDir(p) { subs.append((path: p, name: x, files: count(p, 0))) } else { loose.append(p) }
        }
        return SelectsContents(folder: sel, loose: loose, subs: subs)
    }

    /// What Route to Elvis sends for the ticked parts of 02 Selects, and the sub-collections File Router makes
    /// (only when two or more subfolders are ticked: one subfolder alone goes straight into the job collection).
    static func elvisDrop(_ c: SelectsContents, loose: Bool, subs: [String]) -> (paths: [String], subCollections: [[String: Any]]) {
        let picked = c.subs.filter { subs.contains($0.path) }
        let paths = (loose ? c.loose : []) + picked.map { $0.path }
        let sc: [[String: Any]] = picked.count >= 2 ? picked.map { ["path": $0.path, "name": $0.name] as [String: Any] } : []
        return (paths, sc)
    }

    /// What a turnover sends, as the paths handed to the copy or to File Router: nil with a reason when there is
    /// nothing to send. `list` names a folder's items; `isDir` tells folders apart (both read the disk: background).
    static func sources(_ root: String, scope: TQCTransferScope, list: (String) -> [String], isDir: (String) -> Bool) -> ([String]?, String?) {
        if scope == .wholeJob { return ([root], nil) }
        guard let sel = selectsFolder(root, list: list) else {
            return (nil, "This job has no \u{201C}\(TQCConfig.selectsFolder)\u{201D} folder, so there is nothing to turn over. Nothing was copied.")
        }
        if scope == .selectsAll {
            let any = list(sel).contains { !$0.hasPrefix(".") }
            return any ? ([sel], nil) : (nil, "\u{201C}\(TQC.base(sel))\u{201D} is empty. Nothing was copied.")
        }
        let files = list(sel).filter { !$0.hasPrefix(".") }.sorted().map { TQC.join(sel, $0) }.filter { !isDir($0) }
        return files.isEmpty ? (nil, "\u{201C}\(TQC.base(sel))\u{201D} has no files (only folders, or nothing). Nothing was copied.") : (files, nil)
    }

    /// The job folder's name once archived: "_LTO" added (once).
    static func ltoName(_ name: String) -> String {
        return name.hasSuffix("_LTO") ? name : name + "_LTO"
    }

    /// alpha.153: what Settings keeps for an address as typed or copied: "http://" added when it has no scheme
    /// (Chrome's address bar can hide it), anything from "#" on dropped; nil when it can't be an address.
    static func normalizedAddress(_ s: String) -> String? {
        var t = TQC.strip(s)
        if let h = t.firstIndex(of: "#") { t = String(t[..<h]) }
        if t.isEmpty || t.contains(" ") { return nil }
        let low = t.lowercased()
        if !(low.hasPrefix("http://") || low.hasPrefix("https://")) {
            if low.contains("://") { return nil }
            t = "http://" + t
        }
        return validAddress(t) ? t : nil
    }

    static func validAddress(_ s: String) -> Bool {
        let t = TQC.strip(s).lowercased()
        return (t.hasPrefix("http://") || t.hasPrefix("https://")) && t.count > 8 && !t.contains(" ")
    }

    /// The Basics Dashboard's address, without a trailing slash or anything after "#".
    static func basicsBase(_ address: String) -> String {
        var a = TQC.strip(address)
        if let h = a.firstIndex(of: "#") { a = String(a[..<h]) }
        while a.hasSuffix("/") { a.removeLast() }
        return a
    }

    /// The link that opens the Basics Dashboard with its fields filled (the dashboard page reads "#plprefill=",
    /// fills Shots in the Can's Description and Points - and Photo Packages' Description when `package` - and
    /// leaves Save to the user).
    /// alpha.148: "?pl=<stamp>" makes Chrome load the page again (a tab already on the dashboard got only a new "#",
    /// so a page loaded before the dashboard was updated never read it); the dashboard ignores the query.
    static func basicsLink(_ address: String, name: String, points: Int, package: Bool,
                           stamp: String = String(Int(Date().timeIntervalSince1970 * 1000))) -> String {
        let packet: [String: Any] = ["v": 1, "name": name, "points": String(points), "package": package]
        let json = (try? JSONSerialization.data(withJSONObject: packet, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let enc = json.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return basicsBase(address) + "/?pl=" + stamp + "#plprefill=" + enc
    }

    /// The job's name for the dashboards: Paperwork's Collection name, else the job folder's name.
    static func jobName(_ paperwork: [String: Any]?, root: String) -> String {
        let n = TQC.strip(TQC.str(paperwork?["collection_name"]))
        return n.isEmpty ? TQC.base(root) : n
    }

    /// The Basics Dashboard's points: the job's 3-star pictures in 02 Selects (Paperwork's count).
    static func points(_ paperwork: [String: Any]?) -> Int {
        if let n = paperwork?["three_star_count"] as? NSNumber { return n.intValue }
        if let n = paperwork?["three_star_count"] as? Int { return n }
        return Int(TQC.strip(TQC.str(paperwork?["three_star_count"]))) ?? 0
    }

    /// The AppleScript that shows the Basics Dashboard in Chrome: a tab already on it (any window) gets the link
    /// and comes to the front; otherwise a new tab opens. Arguments: link, base address.
    /// alpha.152: the script that fills the Basics Dashboard's fields once the page has loaded (Chrome runs it in
    /// the tab; needs Chrome's View > Developer > Allow JavaScript from Apple Events, as the Ingest Dashboard). It
    /// works with any version of the dashboard page and answers what it found: filled | norole | nofields | error.
    static func basicsFillJS(name: String, points: Int, package: Bool) -> String {
        let obj: [String: Any] = ["name": name, "points": String(points), "pkg": package]
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        let lit = (String(data: data, encoding: .utf8) ?? "{}")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        // alpha.153: Chrome runs AppleScript's JavaScript in an isolated world: the page's DOM is there, its
        // variables and functions are not (alpha.152 asked for currentRole, never found it, and answered
        // "nofields"). So only the DOM is used: the landing/app blocks, clicks on the page's own buttons, values.
        return "(function(v){try{" +
            "function el(i){return document.getElementById(i);}" +
            "function put(e,x){e.value=x;e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}" +
            "var d=el('e-desc'),p=el('e-pts');" +
            "if(!d||!p)return 'nofields';" +
            "var app=el('app');if(app&&app.style.display==='none')return 'norole';" +
            "var nav=document.querySelector('nav button[data-view=\"entries\"]');if(nav&&!/\\bon\\b/.test(nav.className))nav.click();" +
            "var t=el('etype-shots');if(t&&!/\\bon\\b/.test(t.className))t.click();" +
            "put(d,v.name);put(p,v.points);" +
            "if(v.pkg){var k=el('pkg-desc');if(k)put(k,v.name);}" +
            // alpha.170 (user): Save entry empties the Description, and Shots in the Can / Photo Package share it -
            // switching to the type not saved yet fills it in again (a listener on the page's DOM; the values on
            // the page's root element, so Fill Again updates them and the listener is added once)
            "var r=document.documentElement,first=!r.getAttribute('data-pl-fill');" +
            "r.setAttribute('data-pl-fill','1');r.setAttribute('data-pl-name',v.name);r.setAttribute('data-pl-pts',v.points);" +
            "r.setAttribute('data-pl-pkg',v.pkg?'1':'0');r.setAttribute('data-pl-saved','');" +
            "if(first){document.addEventListener('click',function(ev){var t=ev.target;if(!t||!t.id)return;" +
            "var R=document.documentElement;" +
            "if(t.id==='e-add'){var pk=el('etype-package');R.setAttribute('data-pl-saved',(R.getAttribute('data-pl-saved')||'')+' '+(pk&&/\\bon\\b/.test(pk.className)?'package':'shots'));return;}" +
            "if(t.id!=='etype-package'&&t.id!=='etype-shots')return;" +
            "var want=t.id==='etype-package'?'package':'shots';" +
            "if(want==='package'&&R.getAttribute('data-pl-pkg')!=='1')return;" +
            "if((R.getAttribute('data-pl-saved')||'').indexOf(want)>=0)return;" +
            "setTimeout(function(){var D=el('e-desc');if(D&&D.value.trim()==='')put(D,R.getAttribute('data-pl-name'));" +
            "if(want==='shots'){var P=el('e-pts');if(P&&P.value.trim()==='')put(P,R.getAttribute('data-pl-pts'));}" +
            "var M=el('e-msg');if(M)M.textContent='Filled in from PhotoLab. Check it, then click Save entry.';},80);},true);}" +
            "var m=el('e-msg');if(m)m.textContent='Filled in from PhotoLab. Check it, then click Save entry.';" +
            "d.focus();return 'filled';}catch(e){return 'error';}})(" + lit + ")"
    }

    /// What Turnover says after the Basics Dashboard step (status from TQCFlowChrome.show).
    static func basicsMessage(_ status: String, package: Bool) -> String {
        let save = "Check them and click Save entry" + (package ? "; the Photo Package is in Photo Packages: Add to shared log." : ".")
        switch status {
        case "filled": return "The Basics Dashboard is filled in. " + save
        case "norole": return "The Basics Dashboard has no Post Title chosen in this Chrome yet: choose it there, then click Fill Again."
        case "nofields": return "The page that opened isn\u{2019}t the Basics Dashboard, or it didn\u{2019}t load. Check the dashboard\u{2019}s address in Turnover\u{2019}s Settings\u{2026} and that its server is running, then click Fill Again."
        case "jsoff": return "Chrome didn\u{2019}t let Turnover fill the page: in Chrome choose View > Developer > Allow JavaScript from Apple Events (as for the Ingest Dashboard), then click Fill Again."
        case "nochrome": return "Chrome couldn\u{2019}t be reached, so the dashboard was opened in the default browser; its fields may be empty. Click Fill Again once Chrome is running."
        default: return "Turnover couldn\u{2019}t check the dashboard page. Click Fill Again, or type the values in."
        }
    }

    /// Finds a Chrome tab on the dashboard (or opens one), loads the link, waits for the page, then runs the fill
    /// script in it. Arguments: link, base, script. Answers "OK <status>" (status from the script, or "js<n>"
    /// when Chrome refused to run it).
    static let chromeScript = """
    on run argv
        set theLink to item 1 of argv
        set theBase to item 2 of argv
        set theJS to item 3 of argv
        tell application "Google Chrome"
            activate
            set theTab to missing value
            repeat with w in windows
                set i to 0
                repeat with t in tabs of w
                    set i to i + 1
                    if (URL of t) starts with theBase then
                        set URL of t to theLink
                        set active tab index of w to i
                        set index of w to 1
                        set theTab to t
                        exit repeat
                    end if
                end repeat
                if theTab is not missing value then exit repeat
            end repeat
            if theTab is missing value then
                if (count of windows) is 0 then
                    make new window
                    set URL of active tab of window 1 to theLink
                else
                    tell window 1 to make new tab with properties {URL:theLink}
                end if
                set theTab to active tab of window 1
            end if
            delay 0.5
            repeat 80 times
                if not (loading of theTab) then exit repeat
                delay 0.25
            end repeat
            delay 0.5
            try
                set r to execute theTab javascript theJS
            on error errMsg number errNum
                return "OK js" & (errNum as text)
            end try
        end tell
        return "OK " & (r as text)
    end run
    """
}
