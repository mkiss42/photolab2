// ElvisSelfTest.swift
// 1.0.0-alpha.134: --elvistest. Proves the Elvis client against a stand-in Elvis that answers from memory
// (nothing is sent anywhere): only the listed services can be called (safety), only thumbnails and previews
// can be fetched (safety: never an original, so never a tape), only logging in and out are POSTs (safety),
// every way Elvis says "not logged in" leads to one login and one retry (never a loop, one login for many
// requests at once), listings (folders, collections, the 10,000 limit), the archived flag, queries and the
// field definitions.

import Foundation

final class ElvisSelfTest {
    private let report = Report(title: "PhotoLab Elvis Self-Test")
    private(set) var passed = 0
    private(set) var failed = 0
    private var failures: [String] = []

    private func check(_ code: String, _ what: String, _ ok: Bool, safety: Bool = false, _ detail: String = "") {
        let tag = safety ? " [safety]" : ""
        if ok {
            passed += 1
            report.add("PASS \(code) \(what)\(tag)")
        } else {
            failed += 1
            let line = "FAIL \(code) \(what)\(tag)" + (detail.isEmpty ? "" : " -- \(detail)")
            failures.append(line)
            report.add(line)
        }
    }

    // MARK: The stand-in Elvis

    struct Sent {
        let method: String
        let path: String
        let query: [String: String]
        let form: [String: String]
        let auth: String
        var service: String { return path.hasPrefix("/services/") ? String(path.dropFirst("/services/".count)) : path }
    }

    final class Fake: ElvisTransport {
        private let lock = NSLock()
        private(set) var sent: [Sent] = []
        var answer: (Sent) -> ElvisResponse = { _ in ElvisResponse(status: 200, data: Data("{}".utf8), error: nil) }

        func send(_ r: URLRequest) -> ElvisResponse {
            let c = r.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            var q: [String: String] = [:]
            for i in c?.queryItems ?? [] { q[i.name] = i.value ?? "" }
            var f: [String: String] = [:]
            if let b = r.httpBody, let s = String(data: b, encoding: .utf8) {
                for pair in s.split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
                    if kv.count == 2 { f[kv[0]] = kv[1] }
                }
            }
            let s = Sent(method: r.httpMethod ?? "GET", path: c?.path ?? "", query: q, form: f,
                         auth: r.value(forHTTPHeaderField: "Authorization") ?? "")
            lock.lock(); sent.append(s); lock.unlock()
            return answer(s)
        }

        func count(_ service: String) -> Int { lock.lock(); defer { lock.unlock() }; return sent.filter { $0.service == service }.count }
        var total: Int { lock.lock(); defer { lock.unlock() }; return sent.count }
        func reset() { lock.lock(); sent = []; lock.unlock() }
    }

    private static func json(_ o: [String: Any], _ status: Int = 200) -> ElvisResponse {
        let d = (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
        return ElvisResponse(status: status, data: d, error: nil)
    }
    private static func jsonList(_ a: [[String: Any]]) -> ElvisResponse {
        let d = (try? JSONSerialization.data(withJSONObject: a)) ?? Data()
        return ElvisResponse(status: 200, data: d, error: nil)
    }
    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10])

    /// A stand-in that accepts user "u" / password "p" and issues tokens T1, T2, ...; `valid` says which
    /// token it still accepts (the test "ends the session" by changing it).
    final class Server {
        let fake = Fake()
        private let lock = NSLock()
        private var issued = 0
        var valid = ""
        var expiry: (Sent) -> ElvisResponse = { _ in ElvisSelfTest.json(["errorcode": 401, "message": "Not logged in"]) }
        var search: (Sent) -> ElvisResponse = { _ in ElvisSelfTest.json(["totalHits": 0, "hits": [Any]()]) }
        var browse: (Sent) -> ElvisResponse = { _ in ElvisSelfTest.jsonList([]) }
        var acceptPassword = "p"

        init() {
            fake.answer = { [unowned self] s in
                if s.service == "apilogin" {
                    guard s.form["username"] == "u", s.form["password"] == self.acceptPassword else {
                        return ElvisSelfTest.json(["loginSuccess": false, "loginFaultMessage": "Invalid username or password"])
                    }
                    self.lock.lock(); self.issued += 1; let t = "T\(self.issued)"; self.valid = t; self.lock.unlock()
                    return ElvisSelfTest.json(["loginSuccess": true, "authToken": t, "serverVersion": "6.test"])
                }
                self.lock.lock(); let ok = s.auth == "Bearer " + self.valid; self.lock.unlock()
                if !ok { return self.expiry(s) }
                if s.path.contains("/thumbnail/") || s.path.contains("/preview/") { return ElvisResponse(status: 200, data: ElvisSelfTest.jpeg, error: nil) }
                switch s.service {
                case "search": return self.search(s)
                case "browse": return self.browse(s)
                default: return ElvisSelfTest.json([String: Any]())
                }
            }
        }

        func endSession() { lock.lock(); valid = "expired"; lock.unlock() }
    }

    // MARK: Run

    func run(appVersion: String, systemInfo: String) -> String {
        report.add("App version: \(appVersion)")
        report.add("System: \(systemInfo)")
        services()
        pictures()
        logins()
        listings()
        queries()
        toolsState()
        templates()
        fieldDefinitions()
        ElvisCatalog.shared.client = nil
        ElvisCatalog.shared.archivedField = ""
        report.addSummary("RESULT \(failed == 0 ? "ALL PASSED" : "FAILURES PRESENT")")
        report.addSummary("PASSED \(passed) FAILED \(failed)")
        for f in failures { report.addSummary(f) }
        return report.render()
    }

    private func loggedIn(_ srv: Server) -> ElvisClient? {
        guard let c = try? ElvisClient(server: "http://elvis.example.org", transport: srv.fake) else { return nil }
        c.log = { _ in }
        do { try c.login(user: "u", password: "p") } catch { return nil }
        return c
    }

    private func services() {
        check("T-ELVIS-1", "PhotoLab's Elvis services are exactly apilogin, logout, profile, search, browse",
              ElvisClient.allowedServices == ["apilogin", "logout", "profile", "search", "browse"]
                && ElvisClient.postServices == ["apilogin", "logout"], safety: true)
        let srv = Server()
        guard let c = loggedIn(srv) else { check("T-ELVIS-2", "stand-in login", false); return }
        srv.fake.reset()
        let refused = ["remove", "update", "updatebulk", "move", "copy", "create", "createFolder", "createRelation", "removeRelation",
                       "checkout", "checkin", "undocheckout", "zip", "promote", "removeVersions", "restore", "undelete",
                       "Remove", "../remove", "search/../remove", "searchremove", "browse?x=delete", "api/asset/x/original"]
        var leaked: [String] = []
        for s in refused {
            do { _ = try c.call(s, [("q", "*")]); leaked.append(s) } catch let e as ElvisError where e.kind == .blocked { } catch { leaked.append(s) }
        }
        check("T-ELVIS-2", "every other Elvis service is refused before a request is made (\(refused.count) tried)",
              leaked.isEmpty && srv.fake.total == 0, safety: true, "let through: \(leaked), sent \(srv.fake.total)")
        _ = try? c.search("x", fields: ["filename"])
        _ = try? c.browse("/Zone")
        _ = try? c.profile()
        c.logout()
        let posts = srv.fake.sent.filter { $0.method != "GET" }.map { $0.service }
        check("T-ELVIS-3", "only logging out (and in) is a POST; search, browse and profile are GETs", posts == ["logout"], safety: true, "\(posts)")
        check("T-ELVIS-4", "the password goes in the login's body, never in an address",
              loggedIn(srv) != nil && !srv.fake.sent.contains { $0.service == "apilogin" && $0.query["password"] != nil }, safety: true)
    }

    private func pictures() {
        let srv = Server()
        guard let c = loggedIn(srv) else { check("T-ELVIS-10", "stand-in login", false); return }
        let ok = ["http://elvis.example.org/thumbnail/AB12/*/x.jpg?_=5", "/preview/AB12/previews/maxWidth_1600_maxHeight_1600.jpg/*/x.jpg",
                  "http://elvis.example.org/thumbnail/AB12/*/file.jpg"]
        let bad = ["http://elvis.example.org/file/AB12/*/x.jpg?_=5", "/file/AB12/*/x.nef", "http://elvis.example.org/original/AB12",
                   "http://other.example.org/thumbnail/AB12/*/x.jpg", "https://elvis.example.org/thumbnail/AB12/*/x.jpg",
                   "http://elvis.example.org:8443/thumbnail/AB12/*/x.jpg", "http://elvis.example.org/services/remove?q=x",
                   "http://elvis.example.org/zip/thumbnail/x", "", "http://elvis.example.org/api/asset/AB12/original"]
        check("T-ELVIS-10", "thumbnails and previews of this server are fetched (the ?_= stamp dropped)",
              ok.allSatisfy { c.pictureURL($0) != nil } && c.pictureURL(ok[0])?.query == nil)
        srv.fake.reset()
        var fetched: [String] = []
        for b in bad {
            if c.pictureURL(b) != nil { fetched.append(b) }
            if (try? c.picture(b)) != nil { fetched.append(b) }
        }
        check("T-ELVIS-11", "originals, other servers and other services are never fetched as pictures (\(bad.count) tried)",
              fetched.isEmpty && srv.fake.total == 0, safety: true, "\(fetched)")
        let d = try? c.picture(ok[0])
        check("T-ELVIS-12", "a thumbnail arrives as picture bytes", d.map { ElvisClient.isPicture($0) } ?? false)
    }

    private func logins() {
        // Wrong password: nothing remembered, nothing sent again.
        let srv = Server()
        guard let c = try? ElvisClient(server: "http://elvis.example.org/", transport: srv.fake) else { return }
        c.log = { _ in }
        var refused = false
        do { try c.login(user: "u", password: "wrong") } catch let e as ElvisError { refused = e.kind == .auth } catch {}
        srv.fake.reset()
        var notIn = false
        do { _ = try c.search("x", fields: nil) } catch let e as ElvisError { notIn = e.kind == .notLoggedIn } catch {}
        check("T-ELVIS-20", "a refused login is not remembered (no request, no second login with it)",
              refused && notIn && srv.fake.total == 0 && !c.isLoggedIn)

        // Every way Elvis says "not logged in": one login again, the request repeated once.
        let forms: [(String, ElvisResponse)] = [
            ("HTTP 401", ElvisResponse(status: 401, data: Data(), error: nil)),
            ("HTTP 200 with errorcode 401", ElvisSelfTest.json(["errorcode": 401, "message": "Not logged in"])),
            ("errorcode \"401\" as text", ElvisSelfTest.json(["errorcode": "401", "errorname": "NotLoggedInException"])),
            ("HTML page", ElvisResponse(status: 200, data: Data("<html><title>Error</title><h1>401 Not logged in</h1></html>".utf8), error: nil)),
        ]
        for (i, f) in forms.enumerated() {
            let s = Server()
            s.expiry = { _ in f.1 }
            s.search = { _ in ElvisSelfTest.json(["totalHits": 1, "hits": [["id": "A", "metadata": ["assetPath": "/Z/a.jpg"]] as [String: Any]]]) }
            guard let c2 = loggedIn(s) else { continue }
            s.endSession()
            s.fake.reset()
            let hits = ((try? c2.search("x", fields: ["filename"]))?["hits"] as? [Any])?.count ?? -1
            check("T-ELVIS-2\(i + 1)", "Elvis ended the session (\(f.0)): logged in again once, the search repeated once",
                  hits == 1 && s.fake.count("apilogin") == 1 && s.fake.count("search") == 2 && c2.relogins == 1,
                  "hits \(hits), logins \(s.fake.count("apilogin")), searches \(s.fake.count("search"))")
        }
        // A picture too.
        let sp = Server()
        if let cp = loggedIn(sp) {
            sp.endSession()
            sp.fake.reset()
            let d = try? cp.picture("/thumbnail/AB/*/x.jpg")
            check("T-ELVIS-25", "a thumbnail asked for after the session ended: logged in again, fetched", d != nil && sp.fake.count("apilogin") == 1)
        }
        // Elvis keeps saying "not logged in": no loop.
        let sl = Server()
        if let cl = loggedIn(sl) {
            sl.endSession()
            // the stand-in accepts the login, but every search still says "not logged in"
            sl.expiry = { _ in ElvisSelfTest.json(["errorcode": 401]) }
            sl.search = { _ in ElvisSelfTest.json(["errorcode": 401]) }
            let before = sl.fake.count("search")
            var kind: ElvisError.Kind? = nil
            do { _ = try cl.search("x", fields: nil) } catch let e as ElvisError { kind = e.kind } catch {}
            let searches = sl.fake.count("search") - before
            check("T-ELVIS-26", "Elvis keeps saying \u{201C}not logged in\u{201D}: one login, one retry, then an error (no loop)",
                  kind == .notLoggedIn && searches == 2, "searches \(searches)")
        }
        // Many requests at once when the session ends: one login.
        let sm = Server()
        sm.search = { _ in ElvisSelfTest.json(["totalHits": 0, "hits": [Any]()]) }
        if let cm = loggedIn(sm) {
            sm.endSession()
            sm.fake.reset()
            let errors = Counter()
            DispatchQueue.concurrentPerform(iterations: 12) { _ in
                if (try? cm.search("x", fields: nil)) == nil { errors.add() }
            }
            check("T-ELVIS-27", "12 requests at once after the session ended: one login for all of them",
                  sm.fake.count("apilogin") == 1 && errors.value == 0, "logins \(sm.fake.count("apilogin")), errors \(errors.value)")
        }
        // The password was changed meanwhile: forgotten, the user is asked again.
        let sr = Server()
        if let cr = loggedIn(sr) {
            sr.endSession()
            sr.acceptPassword = "new"
            var kind: ElvisError.Kind? = nil
            do { _ = try cr.search("x", fields: nil) } catch let e as ElvisError { kind = e.kind } catch {}
            check("T-ELVIS-28", "logging in again refused: the login is forgotten and the user asked again",
                  kind == .notLoggedIn && !cr.isLoggedIn && cr.userName == nil)
        }
        check("T-ELVIS-29", "a permission error (403) is not taken for \u{201C}not logged in\u{201D}",
              !ElvisClient.isNotLoggedIn(status: 200, body: (try? JSONSerialization.data(withJSONObject: ["errorcode": 403])) ?? Data())
                && !ElvisClient.isNotLoggedIn(status: 403, body: Data())
                && ElvisClient.isNotLoggedIn(status: 401, body: Data()))
    }

    final class Counter {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    private func hit(_ id: String, _ path: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var md: [String: Any] = ["assetPath": path, "filename": Paths.lastComponent(path), "folderPath": Paths.parent(path),
                                 "fileSize": ["value": 1234, "formatted": "1 KB"] as [String: Any],
                                 "assetModified": ["value": 1765000000000.0, "formatted": "x"] as [String: Any],
                                 "thumbnailState": "yes"]
        for (k, v) in extra { md[k] = v }
        return ["id": id, "metadata": md, "thumbnailUrl": "http://elvis.example.org/thumbnail/\(id)/*/x.jpg?_=1",
                "previewUrl": "http://elvis.example.org/preview/\(id)/previews/*/x.jpg?_=1"]
    }

    private func listings() {
        let cat = ElvisCatalog.shared
        let srv = Server()
        guard let c = loggedIn(srv) else { check("T-ELVIS-30", "stand-in login", false); return }
        cat.client = c
        cat.archivedField = "cf_Archived"
        srv.browse = { s in
            guard s.query["path"] == "/Zone/Job" else { return ElvisSelfTest.jsonList([]) }
            return ElvisSelfTest.jsonList([["name": "Selects", "assetPath": "/Zone/Job/Selects", "directory": true, "collection": false],
                                       ["name": "Best.collection", "assetPath": "/Zone/Job/Best.collection", "directory": false, "collection": true, "containerId": "COL1"]])
        }
        srv.search = { [unowned self] s in
            let q = s.query["q"] ?? ""
            if q == "folderPath:\"/Zone/Job\"" {
                return ElvisSelfTest.json(["totalHits": 4, "hits": [
                    self.hit("A1", "/Zone/Job/DSC_0001.NEF", ["cf_Archived": "true"]),
                    self.hit("A2", "/Zone/Job/DSC_0002.NEF", ["cf_Archived": " TRUE "]),
                    self.hit("A3", "/Zone/Job/DSC_0003.NEF", ["cf_Archived": "false", "checkedOutBy": "someone"]),
                    self.hit("A4", "/Zone/Job/DSC_0004.NEF", ["cf_Archived": "no"]),
                    ["id": "COL1", "metadata": ["assetPath": "/Zone/Job/Best.collection", "name": "Best", "assetDomain": "container"],
                     "thumbnailHits": [["thumbnailUrl": "/thumbnail/A1/*/a.jpg"], ["thumbnailUrl": "/thumbnail/A2/*/b.jpg"]]] as [String: Any]]])
            }
            if q == "parentContainerIds:\"COL1\"" {
                return ElvisSelfTest.json(["totalHits": 2, "hits": [self.hit("A1", "/Zone/Job/DSC_0001.NEF"), self.hit("B9", "/Zone/Other/IMG_9.JPG")]])
            }
            if q == "relatedTo:\"A1\"" {
                return ElvisSelfTest.json(["totalHits": 2, "hits": [self.hit("R1", "/Zone/Job/Layout/DSC_0001.psd"), self.hit("R2", "/Zone/Out/DSC_0001.jpg")]])
            }
            if q.hasPrefix("id:(") {
                let ids = q.dropFirst(4).dropLast().components(separatedBy: " OR ")
                return ElvisSelfTest.json(["totalHits": ids.count, "hits": ids.map { ["id": $0, "metadata": ["assetPath": "/Zone/Big/x", "description": "d"]] as [String: Any] }])
            }
            if q == "folderPath:\"/Zone/Big\"" {
                let start = Int(s.query["start"] ?? "0") ?? 0, num = Int(s.query["num"] ?? "0") ?? 0
                let hits = (start..<min(start + num, 10_050)).map { self.hit("H\($0)", "/Zone/Big/F_\($0).JPG") }
                return ElvisSelfTest.json(["totalHits": 10_050, "hits": hits])
            }
            return ElvisSelfTest.json(["totalHits": 0, "hits": [Any]()])
        }
        let job = ElvisCatalog.virtualPath("/Zone/Job")
        let l = cat.listing(job)
        let names = l.entries.map { $0.name }.sorted()
        check("T-ELVIS-30", "a folder lists its sub-folders, its collection (once) and its items",
              names == ["Best", "DSC_0001.NEF", "DSC_0002.NEF", "DSC_0003.NEF", "DSC_0004.NEF", "Selects"] && l.error == nil, "\(names) \(l.status)")
        let col = ElvisCatalog.virtualPath("/Zone/Job/Best.collection")
        check("T-ELVIS-31", "folders and collections open like folders; items are files",
              l.entries.first { $0.path == col }?.kind == .directory && l.entries.first { $0.name == "Selects" }?.kind == .directory
                && l.entries.first { $0.name == "DSC_0001.NEF" }?.kind == .file && l.entries.first { $0.name == "DSC_0001.NEF" }?.size == 1234)
        let arch = ["DSC_0001.NEF", "DSC_0002.NEF", "DSC_0003.NEF", "DSC_0004.NEF"].map { cat.ref(job + "/" + $0)?.archived ?? false }
        check("T-ELVIS-32", "archived only when the field holds \u{201C}true\u{201D} (not false, no or empty)", arch == [true, true, false, false], "\(arch)")
        check("T-ELVIS-33", "badges: archived, checked out",
              cat.badges(job + "/DSC_0001.NEF").first?.contains("Archived") == true && cat.badges(job + "/DSC_0003.NEF").first?.contains("someone") == true
                && cat.badges(job + "/DSC_0004.NEF").isEmpty)
        let m = cat.listing(col)
        check("T-ELVIS-34", "a collection lists its members, wherever they live",
              m.entries.map { $0.path }.sorted() == [ElvisCatalog.virtualPath("/Zone/Job/DSC_0001.NEF"), ElvisCatalog.virtualPath("/Zone/Other/IMG_9.JPG")],
              "\(m.entries.map { $0.path })")
        check("T-ELVIS-35", "a collection's picture is made of its members' thumbnails", cat.ref(col)?.memberThumbs.count == 2)
        srv.fake.reset()
        let first = cat.listing(ElvisCatalog.virtualPath("/Zone/Big"), sort: "assetModified-desc")
        let firstAsk = srv.fake.sent.filter { $0.service == "search" }
        check("T-ELVIS-39", "a big folder: the first 200 only, in the list's order, with the total and what comes next",
              first.entries.count == 200 && first.total == 10_050 && first.next?.start == 200 && firstAsk.count == 1
                && firstAsk.first?.query["num"] == "200" && firstAsk.first?.query["sort"] == "assetModified-desc" && first.status.contains("200 of 10,050"),
              "\(first.entries.count) entries, next \(first.next?.start ?? -1), \(first.status)")
        var all = first.entries
        var next = first.next
        var pages = 1
        while let n = next, pages < 100 {
            let p = cat.nextPage(n)
            all += p.entries
            next = p.next
            pages += 1
        }
        let last = all.last
        let biggest = srv.fake.sent.filter { $0.service == "search" }.map { (Int($0.query["start"] ?? "0") ?? 0) + (Int($0.query["num"] ?? "0") ?? 0) }.max() ?? 0
        let unique = Set(all.map { $0.path }).count
        check("T-ELVIS-36", "page by page up to Elvis's 10,000, then a last item \u{201C}50 more items can't be shown by Elvis\u{201D}",
              all.count == 10_001 && unique == 10_001 && pages == 50 && last.map { ElvisCatalog.isMoreEntry($0.path) && $0.name.hasPrefix("50 more") } == true
                && biggest <= 10_000,
              "\(all.count) entries in \(pages) pages, last \(last?.name ?? "-"), asked up to \(biggest)")
        srv.fake.reset()
        let many = all.prefix(120).map { $0.path }
        let err = cat.fetchRecords(Array(many))
        let asked = srv.fake.sent.filter { $0.service == "search" }
        let again = cat.fetchRecords(Array(many))
        check("T-ELVIS-65", "many assets' records: 50 per request (id:(a OR b ...)), every field; asked once",
              err == nil && asked.count == 3 && asked.allSatisfy { ($0.query["q"] ?? "").hasPrefix("id:(") && $0.query["metadataToReturn"] == nil }
                && again == nil && srv.fake.sent.filter { $0.service == "search" }.count == 3,
              "\(asked.count) requests, \(err ?? "ok")")
        srv.fake.reset()
        let rel = cat.related(job + "/DSC_0001.NEF")
        let relAsked = srv.fake.sent.filter { $0.service == "search" }
        let notAsset = cat.related(job + "/Selects")
        check("T-ELVIS-66", "Relations: one search relatedTo:\"id\" by name, read-only; a folder has none (Elvis not asked)",
              rel.entries.map { $0.name } == ["DSC_0001.psd", "DSC_0001.jpg"] && rel.status == "2 related assets" && relAsked.count == 1
                && relAsked[0].query["sort"] == "filename" && ElvisCatalog.relationsQuery("a\"b") == "relatedTo:\"a\\\"b\""
                && notAsset.entries.isEmpty && srv.fake.sent.filter { $0.service == "search" }.count == 1,
              "\(rel.entries.map { $0.name }) \(rel.status) / \(relAsked.count) asked")
        cat.archivedField = ""
        _ = cat.listing(job)
        check("T-ELVIS-37", "no archived field set: no archived badges", cat.badges(job + "/DSC_0001.NEF").isEmpty)
        cat.client = nil
        let out = cat.listing(job)
        check("T-ELVIS-38", "not logged in: nothing listed, the reason given", out.entries.isEmpty && out.error?.kind == .notLoggedIn)
    }

    private func templates() {
        let fields = [
            ElvisField(name: "description", category: "General", description: "", editable: true, multivalue: false, datatype: "text",
                       fileFields: true, predefined: [], tags: ["XMP-dc:Description", "IPTC:Caption-Abstract"]),
            ElvisField(name: "tags", category: "General", description: "", editable: true, multivalue: true, datatype: "text",
                       fileFields: true, predefined: [], tags: ["XMP-dc:Subject", "IPTC:Keywords"]),
            ElvisField(name: "created", category: "General", description: "", editable: false, multivalue: false, datatype: "datetime",
                       fileFields: true, predefined: [], tags: ["ExifIFD:DateTimeOriginal", "xmlPath:substring(.//x, 0, 24)"]),
            ElvisField(name: "cameraModel", category: "EXIF", description: "", editable: false, multivalue: false, datatype: "text",
                       fileFields: true, predefined: [], tags: ["IFD0:Model"]),
            ElvisField(name: "rating", category: "General", description: "", editable: true, multivalue: false, datatype: "number",
                       fileFields: true, predefined: [], tags: ["XMP-xmp:Rating"]),
            ElvisField(name: "status", category: "General", description: "", editable: true, multivalue: false, datatype: "text",
                       fileFields: false, predefined: [], tags: nil),
        ]
        let md: [String: Any] = ["description": "A caption", "tags": ["one", "two"], "created": ["value": 0.0, "formatted": "x"] as [String: Any],
                                 "cameraModel": "Camera X", "rating": ["value": 4, "formatted": "4"] as [String: Any], "status": "Final"]
        let rec = ElvisCatalog.templateRecord(md, fields: fields)
        let text = "{caption}\n{keywords}\n{modl}\n{rating}\n{headline}\n{filename}"
        let out = InfoTemplate.render(text, rec: rec, path: "/Zone/Job/DSC_0001.NEF")
        check("T-ELVIS-60", "File Info filled from Elvis: fields under their file tags; missing ones left out",
              out == "A caption\none, two\nCamera X\n4\nDSC_0001.NEF" && rec["XMP-dc:Description"] != nil && rec["IPTC:Caption-Abstract"] != nil
                && rec.keys.allSatisfy { !$0.lowercased().hasPrefix("xmlpath") } && rec["ExifIFD:DateTimeOriginal"] == nil,
              "\(out.replacingOccurrences(of: "\n", with: " | ")) / \(rec.keys.sorted())")
        let dated = ElvisCatalog.templateRecord(["created": ["value": 1_765_000_000_000.0, "formatted": "x"] as [String: Any]], fields: fields)
        let d = dated["ExifIFD:DateTimeOriginal"] as? String ?? ""
        check("T-ELVIS-61", "Elvis dates become file-style dates (YYYY:MM:DD HH:MM:SS)", d.count == 19 && d.hasPrefix("2025:12:"), d)
        check("T-ELVIS-63", "Elvis's orders: Imported newest first by default; titles and directions read back",
              ElvisCatalog.defaultSort == "assetCreated-desc" && ElvisCatalog.sortTitle("assetCreated-desc") == "Imported \u{2193}"
                && ElvisCatalog.sortTitle("filename-asc") == "File Name \u{2191}" && ElvisCatalog.sortTitle("relevance") == "Relevance"
                && ElvisCatalog.splitSort("created-asc").field == "created" && ElvisCatalog.splitSort("created-asc").descending == false)
        let mrFields = [fields[0], fields[5], ElvisField(name: "cameraModel", category: "EXIF", description: "", editable: false, multivalue: false,
                                                          datatype: "text", fileFields: true, predefined: [], tags: ["IFD0:Model"])]
        let shown = ElvisCatalog.metaRows(["description": "A caption", "status": "", "textContent": "long", "extraField": "x"], fields: mrFields,
                                          showEmpty: false, find: "")
        let found = ElvisCatalog.metaRows(["description": "A caption", "cameraModel": "Camera X"], fields: mrFields, showEmpty: true, find: "camera")
        check("T-ELVIS-64", "Elvis Metadata rows: by category in the definitions' order, empty fields hidden, unlisted fields last, a field found by name or value",
              shown.map { $0.name } == ["description", "extraField"] && shown[0].fileFields && shown[0].editable && shown[1].category.isEmpty
                && found.map { $0.name } == ["cameraModel"] && !found[0].editable,
              "\(shown.map { $0.name }) / \(found.map { $0.name })")
        check("T-ELVIS-62", "Elvis's order follows the list's sort",
              ElvisCatalog.sortParam("name", ascending: true) == "filename" && ElvisCatalog.sortParam("modified", ascending: false) == "assetModified-desc"
                && ElvisCatalog.sortParam("size", ascending: true) == "fileSize" && ElvisCatalog.sortParam("match", ascending: true) == "filename")
    }

    private func toolsState() {
        let known = ["metadata", "relations", "print"]
        check("T-ELVIS-67", "Elvis Tools: open tools kept in the strip's order, unknown and doubled ones dropped, one toggles open and shut",
              ElvisToolsState.parse("print, metadata,bogus,print", known: known) == ["metadata", "print"]
                && ElvisToolsState.toggled(["print"], "relations", known: known) == ["relations", "print"]
                && ElvisToolsState.toggled(["metadata", "print"], "metadata", known: known) == ["print"]
                && ElvisToolsState.encode(["print", "metadata"], known: known) == "metadata,print" && ElvisToolsState.parse("", known: known).isEmpty)
        check("T-ELVIS-68", "Elvis Tools: the docked width stays usable",
              ElvisToolsState.clampWidth(10) == ElvisToolsState.minWidth && ElvisToolsState.clampWidth(5000) == ElvisToolsState.maxWidth
                && ElvisToolsState.clampWidth(.nan) == 340 && ElvisToolsState.clampWidth(400) == 400)
    }

    private func queries() {
        check("T-ELVIS-40", "search in a folder: everything below it",
              ElvisCatalog.query(text: "smith", extensions: [], scope: ElvisCatalog.virtualPath("/Zone/Job"), collectionID: nil) == "(smith) AND ancestorPaths:\"/Zone/Job\"")
        check("T-ELVIS-41", "search in a collection: its members; with types",
              ElvisCatalog.query(text: "", extensions: ["NEF", "jpg"], scope: ElvisCatalog.virtualPath("/Z/B.collection"), collectionID: "C1")
                == "extension:(nef OR jpg) AND parentContainerIds:\"C1\"")
        check("T-ELVIS-42", "search at the top: all of Elvis", ElvisCatalog.query(text: "x", extensions: [], scope: ElvisCatalog.root, collectionID: nil) == "(x)")
        check("T-ELVIS-43", "query values escaped (a leading - is not NOT; quotes inside a phrase)",
              ElvisClient.escapeTerm("-a:b c") == "\\-a\\:b\\ c" && ElvisClient.quoted("a\"b\\c") == "\"a\\\"b\\\\c\"")
        check("T-ELVIS-44", "paths: Elvis's and PhotoLab's", ElvisCatalog.elvisPath(ElvisCatalog.root) == "/"
              && ElvisCatalog.elvisPath(ElvisCatalog.root + "/Z/J") == "/Z/J" && ElvisCatalog.virtualPath("/Z/J") == ElvisCatalog.root + "/Z/J"
              && !ElvisCatalog.isElvis("/.photolab-elvisX") && ElvisCatalog.shared.displayPath(ElvisCatalog.root + "/Z/J") == "Elvis/Z/J")
        check("T-ELVIS-45", "bad server addresses are refused",
              (try? ElvisClient(server: "elvis")) == nil && (try? ElvisClient(server: "ftp://elvis")) == nil
                && (try? ElvisClient(server: "http://elvis/services")) == nil && (try? ElvisClient(server: "https://elvis.example.org/")) != nil)
    }

    private func fieldDefinitions() {
        let json = """
        {"filename": {"Description": "Whole file name.", "editable": false, "datatype": "text", "fieldCategory": "File"},
         "folderPath": {"Description": "Folder.", "editable": false, "datatype": "text", "fieldCategory": "File"},
         "assetPath": {"Description": "Path.", "editable": false, "datatype": "text", "fieldCategory": "System"},
         "description": {"fileFields": ["XMP-dc:Description", "IPTC:Caption-Abstract"], "editable": true, "datatype": "text", "fieldCategory": "General"},
         "status": {"predefinedValues": ["New", "Final"], "onlyFromList": false, "editable": "true", "multivalue": "false", "fieldCategory": "General"}}
        """
        let j = ElvisFields.parse(Data(json.utf8)) ?? []
        check("T-ELVIS-50", "field definitions from the converter's JSON, in the file's order",
              j.map { $0.name } == ["filename", "folderPath", "assetPath", "description", "status"], "\(j.map { $0.name })")
        let d = j.first { $0.name == "description" }, s = j.first { $0.name == "status" }, f = j.first { $0.name == "filename" }
        check("T-ELVIS-51", "fileFields, editable (true or \"true\"), categories, value lists",
              d?.fileFields == true && d?.editable == true && s?.fileFields == false && s?.editable == true && s?.predefined == ["New", "Final"]
                && f?.editable == false && f?.category == "File")
        let html = """
        <html><head><title>Asset info</title></head><body><table>
        <tr><td colspan="4"><h2>File</h2></td></tr>
        <tr><td>filename</td><td>Whole file name.</td><td><strong>editable</strong>=false<br/><strong>datatype</strong>=text</td><td><strong>multivalue</strong>=false</td></tr>
        <tr><td>assetPath</td><td>Full path.</td><td><strong>editable</strong>=false</td><td><strong>datatype</strong>=text</td></tr>
        <tr><td>folderPath</td><td>Folder.</td><td><strong>editable</strong>=false</td><td></td></tr>
        <tr><td colspan="4"><h2>General</h2></td></tr>
        <tr><td>description</td><td>The caption.<br/><strong>fileFields</strong><br/>XMP-dc:Description<br/>IPTC:Caption-Abstract</td><td><strong>editable</strong>=true</td><td><strong>datatype</strong>=text</td></tr>
        <tr><td>status</td><td>Status of the file.<strong>predefinedValues</strong>(onlyFromList=false)<br/>New<br/>Final</td><td><strong>editable</strong>=true</td><td><strong>multivalue</strong>=true</td></tr>
        </table></body></html>
        """
        let h = ElvisFields.parse(Data(html.utf8)) ?? []
        let hd = h.first { $0.name == "description" }, hs = h.first { $0.name == "status" }, hf = h.first { $0.name == "filename" }
        check("T-ELVIS-52", "field definitions from the admin page saved as HTML",
              h.map { $0.name } == ["filename", "assetPath", "folderPath", "description", "status"]
                && hd?.fileFields == true && hd?.category == "General" && hd?.editable == true
                && hs?.predefined == ["New", "Final"] && hs?.fileFields == false && hs?.multivalue == true
                && hf?.editable == false && hf?.category == "File",
              "\(h.map { "\($0.name)/\($0.category)/ff=\($0.fileFields)/ed=\($0.editable)/\($0.predefined)" })")
        check("T-ELVIS-53", "a file that isn't field definitions is refused",
              ElvisFields.parse(Data("{\"a\": {\"editable\": true}}".utf8)) == nil && ElvisFields.parse(Data("<html><body>hello</body></html>".utf8)) == nil)
        let kept = ElvisFields.decode(ElvisFields.encode(j))
        check("T-ELVIS-54", "field definitions kept and read back unchanged", kept == j)
        check("T-ELVIS-55", "each field's file tags are kept (File Info reads them)",
              d?.tags == ["XMP-dc:Description", "IPTC:Caption-Abstract"] && s?.tags == [] && hd?.tags == ["XMP-dc:Description", "IPTC:Caption-Abstract"])
    }
}
