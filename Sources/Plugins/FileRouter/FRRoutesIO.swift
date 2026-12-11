// FRRoutesIO.swift - File Router: export routes (drop zones) to a file and import them into someone else's
// File Router (user 2026-12-10). Foundation only (FRSelfTest checks it). Logins are never in the file: they
// live in the Keychain, not in the settings; the server address is not exported either (each Mac keeps its own).

import Foundation

enum FRRoutesIO {
    static let kind = "photolab.filerouter.routes"
    static let version = 1
    static let fileName = "File Router Routes.json"

    /// The zones that can be exported: all but the built-in automatic "Jobs" zone, which every File Router has.
    static func exportable(_ s: J) -> [J] {
        return (s["zones"] as? [J] ?? []).filter { FR.str($0["mode"]) != "auto" }
    }

    /// The file's content for the zones with these ids, in the settings' order.
    static func exportDoc(_ s: J, ids: [String], date: String) -> J {
        let want = Set(ids)
        let zones: [J] = exportable(s).filter { want.contains(FR.str($0["id"])) }.map { z in
            var c = z
            c.removeValue(forKey: "id")              // the importing Mac gives its own
            return c
        }
        return ["kind": kind, "v": version, "exported": date, "zones": zones]
    }

    /// The zones in an exported file (each checked by the same rules as saved settings when it is merged).
    static func parse(_ data: Data) throws -> [J] {
        guard let o = (try? JSONSerialization.jsonObject(with: data, options: [])) as? J, FR.str(o["kind"]) == kind else {
            throw FRSettingsError("That file isn\u{2019}t a File Router routes file (made with Export Routes\u{2026}). Nothing was changed.")
        }
        if (FR.int(o["v"]) ?? 0) > version {
            throw FRSettingsError("That routes file was made by a newer File Router. Update PhotoLab on this Mac, then import it. Nothing was changed.")
        }
        let zones = (o["zones"] as? [Any] ?? []).compactMap { $0 as? J }.filter {
            ["preset", "tree", "shortcut"].contains(FR.str($0["mode"])) && !FR.strip(FR.str($0["name"])).isEmpty
        }
        if zones.isEmpty { throw FRSettingsError("That routes file has no routes in it. Nothing was changed.") }
        return zones
    }

    struct Item {
        var zone: J
        var name: String { return FR.strip(FR.str(zone["name"])) }
        /// The id of a zone on this Mac with the same name (case and spaces ignored), if any.
        var clash: String?
    }

    enum Choice { case add, replace, keepBoth, skip }

    static func plan(_ incoming: [J], current: J) -> [Item] {
        var byName: [String: String] = [:]
        for z in current["zones"] as? [J] ?? [] { byName[FR.strip(FR.str(z["name"])).lowercased()] = FR.str(z["id"]) }
        return incoming.map { Item(zone: $0, clash: byName[FR.strip(FR.str($0["name"])).lowercased()]) }
    }

    /// One line on where a route sends what is dropped.
    static func describe(_ z: J) -> String {
        switch FR.str(z["mode"]) {
        case "preset": return "Elvis folder " + FR.str(z["folder"]) + (FR.strip(FR.str(z["collection"])).isEmpty ? "" : ", collection \u{201C}\(FR.str(z["collection"]))\u{201D}")
        case "tree": return "automatic, Elvis root " + FR.str(z["root"]) + " (\((z["categories"] as? [Any] ?? []).count) categories)"
        case "shortcut": return "copies into " + FR.str(z["path"])
        default: return ""
        }
    }

    /// A free name for a kept-both copy: "Name (2)", "Name (3)"... within the 40 characters a name may have.
    static func freeName(_ name: String, taken: Set<String>) -> String {
        var n = 2
        while true {
            let tail = " (\(n))"
            let cand = String(name.prefix(40 - tail.count)) + tail
            if !taken.contains(cand.lowercased()) { return cand }
            n += 1
        }
    }

    /// The settings with the chosen routes added / replaced (a replaced zone keeps its id and its place, so
    /// whatever refers to it - Turnover's zone names, the order on the Drop zones tab - stays right).
    static func merge(_ current: J, _ decisions: [(Item, Choice)]) throws -> J {
        var s = current
        var zones = s["zones"] as? [J] ?? []
        var taken = Set(zones.map { FR.strip(FR.str($0["name"])).lowercased() })
        for (item, choice) in decisions {
            var z = item.zone
            if choice == .skip { continue }
            if choice == .replace, let id = item.clash, let i = zones.firstIndex(where: { FR.str($0["id"]) == id }),
               FR.str(zones[i]["mode"]) != "auto" {
                z["id"] = id
                z["name"] = zones[i]["name"] ?? z["name"]
                zones[i] = z
                continue
            }
            z["id"] = "z-" + FR.shortID()
            if taken.contains(item.name.lowercased()) { z["name"] = freeName(item.name, taken: taken) }
            taken.insert(FR.str(z["name"]).lowercased())
            zones.append(z)
        }
        s["zones"] = zones
        return try FRConfig.validate(s)
    }
}
