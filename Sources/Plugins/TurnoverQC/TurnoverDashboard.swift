// TurnoverDashboard.swift - Turnover QC plugin (alpha.59): "Add to Dashboard" (TQCDashboard.m of the app).
// Puts the ten Paperwork fields into the tracking board's ADD NEW dialog in Google Chrome (the board is
// not changed): finds the board's tab (or opens its address), logs in to the suite with the saved login
// when it lands on a login page, opens ADD NEW, fills the boxes, brings Chrome forward. It never clicks
// Apply. The page scripts and the AppleScript are the app's, word for word (Resources/dashboard-*.js /
// .applescript). The board address and the login are the app's own (its preferences and its Keychain
// item), so both find the same board. The login never goes in a file or on a command line: the
// AppleScript, with the login script in it, reaches osascript on its input.

import Foundation
import Security

enum TQCDashboard {
    static let appDomain = "org.stills.turnover-qc-archive-prep"      // the Turnover QC app's preferences
    static let addressKey = "DashboardAddress", userKey = "DashboardLoginUser"
    static let keychainService = "Turnover QC - tracking board login"

    static let fieldMap: [(String, String)] = [
        ("collection_name", "add_title"), ("org_cont", "add_orgCont"), ("specific_location", "add_location"),
        ("category", "add_category"), ("sub_category", "add_subCategory"), ("description", "add_description"),
        ("date_shot", "add_dateShot"), ("file_count", "add_filesNum"), ("creator_name", "add_creator"), ("asset_path", "add_assetPath")]

    static func resource(_ name: String) -> String {
        return (try? String(contentsOfFile: TQC.join(Bundle.main.resourcePath ?? "", name), encoding: .utf8)) ?? ""
    }
    static let core = resource("dashboard-page.js")
    static let appleScript = resource("dashboard.applescript")

    static var prefs: UserDefaults { return UserDefaults(suiteName: appDomain) ?? .standard }

    static func fields(_ values: [String: String]) -> [[String]] {
        var labels: [String: String] = [:]
        for (k, l) in TQCPaperwork.fields { labels[k] = l }
        return fieldMap.map { [$0.1, values[$0.0] ?? "", labels[$0.0] ?? $0.0] }
    }

    /// JSON that is plain ASCII (everything else as \uXXXX).
    static func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: []), let s = String(data: d, encoding: .utf8) else { return "[]" }
        var out = ""
        for u in s.utf16 { if u < 0x7f { out.unicodeScalars.append(UnicodeScalar(u)!) } else { out += String(format: "\\u%04x", Int(u)) } }
        return out
    }

    static func script(_ action: String, _ fields: Any? = nil, replace: Bool = false) -> String {
        return "\(core)(\"\(action)\",\(json(fields ?? [Any]())),\(replace ? "true" : "false"))"
    }

    static func bookmarkPacket(_ values: [String: String]) -> String { return "TQC1:" + json(fields(values)) }

    // MARK: address + login (the app's)

    static var boardAddress: String {
        get { return TQC.strip(prefs.string(forKey: addressKey)) }
        set {
            let a = TQC.strip(newValue)
            if a.isEmpty { prefs.removeObject(forKey: addressKey) } else { prefs.set(a, forKey: addressKey) }
        }
    }

    static var loginUser: String { return prefs.string(forKey: userKey) ?? "" }

    static func query(_ user: String) -> [String: Any] {
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: user]
    }

    static func savedPassword() -> String? {
        let user = loginUser
        if user.isEmpty { return nil }
        var q = query(user)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var res: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &res) == errSecSuccess, let d = res as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static var hasSavedLogin: Bool {
        let user = loginUser
        if user.isEmpty { return false }
        var q = query(user)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    static func saveLogin(user u: String, password: String) -> (Bool, String) {
        let user = TQC.strip(u)
        if user.isEmpty || password.isEmpty { return (false, "Type both the username and the password.") }
        removeLogin()
        var add = query(user)
        add[kSecValueData as String] = password.data(using: .utf8)
        add[kSecAttrLabel as String] = keychainService
        let st = SecItemAdd(add as CFDictionary, nil)
        if st != errSecSuccess { App.log.warn("W-TQC-6 the tracking board login could not be kept in the Keychain (\(st))"); return (false, "The Keychain didn\u{2019}t accept it (error \(st)).") }
        prefs.set(user, forKey: userKey)
        App.log.info("TQC-7 tracking board login saved to the Keychain")
        return (true, "Saved in this Mac\u{2019}s Keychain.")
    }

    static func removeLogin() {
        let user = loginUser
        if !user.isEmpty { SecItemDelete(query(user) as CFDictionary) }
        prefs.removeObject(forKey: userKey)
    }

    // MARK: results

    static func asStr(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// status: ok | partial | notempty | jsoff | nochrome | nodash | notboard | nobutton | noopen | asleep |
    ///         needlogin | loginfail | loginform | timeout | error;  message; fields (notempty)
    static func interpret(_ output: String, code: Int32, stderr err: String) -> [String: Any] {
        let out = TQC.strip(output)
        func result(_ s: String, _ m: String) -> [String: Any] { return ["status": s, "message": m] }
        if out.hasPrefix("OK|") {
            guard let j = (try? JSONSerialization.jsonObject(with: Data(out.dropFirst(3).utf8), options: [])) as? [String: Any] else {
                return result("error", "Chrome answered, but not in the expected way. Check the dialog in Chrome.")
            }
            let missing = (j["missing"] as? [Any] ?? []).map { TQC.str($0) }, wrong = (j["wrong"] as? [Any] ?? []).map { TQC.str($0) }
            if TQC.str(j["status"]) == "notempty" {
                let busy = (j["fields"] as? [Any] ?? []).map { TQC.str($0) }
                return ["status": "notempty", "fields": busy, "message": "The dashboard dialog already has something different in: \(busy.joined(separator: ", "))."]
            }
            let page = TQC.str(j["page"])
            if page.hasPrefix("http") { boardAddress = page }
            var msg = "Filled \((j["filled"] as? NSNumber)?.intValue ?? 0) of 10 fields in the dashboard\u{2019}s new-job dialog. Check them in Chrome, then click Apply."
            if !missing.isEmpty { msg += " Not found in the dialog: \(missing.joined(separator: ", ")) (the dashboard may have changed)." }
            if !wrong.isEmpty { msg += " The dialog didn\u{2019}t accept: \(wrong.joined(separator: ", "))." }
            return result(missing.isEmpty && wrong.isEmpty ? "ok" : "partial", msg)
        }
        var codeName = "error", detail = ""
        if out.hasPrefix("ERR|") {
            let parts = out.components(separatedBy: "|")
            if parts.count > 1 { codeName = parts[1] }
            if parts.count > 2 { detail = TQC.strip(parts[2...].joined(separator: "|")) }
        } else if err.contains("JavaScript") {
            codeName = "jsoff"
        }
        let known = !boardAddress.isEmpty
        let settings = "Tracking Board\u{2026} (in the Paperwork window)"
        switch codeName {
        case "jsoff":
            return result("jsoff", "Chrome isn\u{2019}t letting Turnover QC fill in pages yet.\n\nIn Chrome\u{2019}s menu bar choose View > Developer > Allow JavaScript from Apple Events. The menu closes when you click it, so open View > Developer again to check: it should now have a check mark. Then click Add to Dashboard again.\n\nIf clicking it with the mouse doesn\u{2019}t take, Chrome may be ignoring the mouse (some mouse software causes this): open the menu, use the arrow keys to reach the item and press Return.")
        case "nochrome":
            return result(codeName, "Google Chrome isn\u{2019}t open, and the board\u{2019}s address isn\u{2019}t known yet. Put it in \(settings) (or open the board in Chrome once), then click Add to Dashboard again.")
        case "nodash":
            return result(codeName, known ? "Couldn\u{2019}t find or open the tracking board in Chrome. Check the address in \(settings), then try again."
                : "Couldn\u{2019}t find the tracking board in Chrome. Open it in a Chrome tab (or put its address in \(settings)), then click Add to Dashboard again.")
        case "notboard":
            return result(codeName, "Opened the board\u{2019}s address, but the page that came up isn\u{2019}t the board (no ADD NEW button). Check the address in \(settings), or open the board yourself, then try again.")
        case "needlogin":
            return result(codeName, "The suite is asking you to log in. Save your login in \(settings) so Turnover QC can do it, or log in yourself in Chrome, then click Add to Dashboard again.")
        case "loginfail":
            return result(codeName, "Turnover QC logged in with the saved login, but the login page came back. Check the username and password in \(settings) (or log in yourself in Chrome, in case the suite needs an extra step), then try again.")
        case "loginform":
            return result(codeName, "Turnover QC couldn\u{2019}t fill in this login page (\(detail == "nouser" ? "no username box found" : (detail.isEmpty ? "unexpected page" : detail))). Log in yourself in Chrome, then click Add to Dashboard again.")
        case "nobutton":
            return result(codeName, "Found the tracking board, but not its ADD NEW button. Close any other dialog on the board (or click ADD NEW yourself), then click Add to Dashboard again.")
        case "noopen":
            return result(codeName, "Kept clicking ADD NEW, but the new-job dialog didn\u{2019}t open (up to 60 seconds on a freshly opened board). Click ADD NEW yourself, then click Add to Dashboard again. If this keeps happening, send these details: \(detail.isEmpty ? "none" : detail)")
        case "asleep":
            return result(codeName, "Found the tracking board\u{2019}s tab, but it didn\u{2019}t respond. Click on that tab in Chrome (or reload it), then click Add to Dashboard again.")
        case "timeout":
            return result(codeName, "Chrome didn\u{2019}t answer within 4 minutes. Click the tracking board\u{2019}s tab in Chrome so it\u{2019}s showing, check Chrome isn\u{2019}t showing a message, then try again.")
        default:
            var more = TQC.strip(err.isEmpty ? output : err)
            if more.contains("Google Chrome") && more.contains("-1728") { more = "Google Chrome doesn\u{2019}t seem to be installed in Applications." }
            if more.count > 300 { more = String(more.prefix(300)) + "\u{2026}" }
            return result("error", "Couldn\u{2019}t talk to Chrome (code \(code)). \(more.isEmpty ? "No details." : more)")
        }
    }

    // MARK: run (off the main thread)

    static func fill(_ values: [String: String], replace: Bool) -> [String: Any] {
        if core.isEmpty || appleScript.isEmpty { return ["status": "error", "message": "The dashboard scripts are missing from the plugin."] }
        let user = loginUser
        let pass = savedPassword()               // the Keychain (macOS may ask to allow it)
        let loginJS = (!user.isEmpty && !(pass ?? "").isEmpty) ? script("login", [user, pass!]) : ""
        let text = appleScript.replacingOccurrences(of: "__LOGIN_JS__", with: asStr(loginJS))
        let args = ["-", script("probe"), script("open"), script("check"), script("fill", fields(values), replace: replace),
                    script("retry"), script("diag"), boardAddress, "", script("ready")]
        let p = Process()
        p.launchPath = "/usr/bin/osascript"
        p.arguments = args
        let inP = Pipe(), outP = Pipe(), errP = Pipe()
        p.standardInput = inP; p.standardOutput = outP; p.standardError = errP
        var out = Data(), err = Data()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { out = outP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { err = errP.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        p.launch()
        inP.fileHandleForWriting.write(Data(text.utf8))
        inP.fileHandleForWriting.closeFile()
        let timedOut = g.wait(timeout: .now() + 240) == .timedOut
        if timedOut { p.terminate() }
        p.waitUntilExit()
        let res = timedOut ? interpret("ERR|timeout|", code: -1, stderr: "")
                           : interpret(String(data: out, encoding: .utf8) ?? "", code: p.terminationStatus, stderr: String(data: err, encoding: .utf8) ?? "")
        App.log.info("TQC-8 add to dashboard: \(TQC.str(res["status"]))")      // values, addresses and logins are never logged
        return res
    }
}
