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
    static let chromeScript = """
    on run argv
        set theLink to item 1 of argv
        set theBase to item 2 of argv
        tell application "Google Chrome"
            activate
            set found to false
            repeat with w in windows
                set i to 0
                repeat with t in tabs of w
                    set i to i + 1
                    if (URL of t) starts with theBase then
                        set URL of t to theLink
                        set active tab index of w to i
                        set index of w to 1
                        set found to true
                        exit repeat
                    end if
                end repeat
                if found then exit repeat
            end repeat
            if not found then
                if (count of windows) is 0 then
                    make new window
                    set URL of active tab of window 1 to theLink
                else
                    tell window 1 to make new tab with properties {URL:theLink}
                end if
            end if
        end tell
        return "OK"
    end run
    """
}
