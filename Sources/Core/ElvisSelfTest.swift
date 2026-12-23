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

        /// alpha.141: what a download answers (status, and a readable file standing for the one Elvis sends).
        var downloadFile: (Sent) -> (status: Int, file: String?) = { _ in (404, nil) }
        private(set) var uploads: [(sent: Sent, length: Int64, head: String)] = []

        func upload(_ r: URLRequest, body: ElvisUploadBody, progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool) -> ElvisResponse {
            let s = record(r)
            lock.lock(); uploads.append((s, body.length, String(decoding: body.head, as: UTF8.self))); lock.unlock()
            progress?(body.length)
            return answer(s)
        }

        func download(_ r: URLRequest, progress: ((Int64) -> Void)?, isCancelled: @escaping () -> Bool,
                      receive: @escaping (String, Int, Data) throws -> String) -> (placed: String?, error: Error?) {
            let s = record(r)
            let a = downloadFile(s)
            guard let f = a.file else { return (nil, ElvisError(.network, "no answer")) }
            var head = Data()
            if let h = FileHandle(forReadingAtPath: f) { head = h.readData(ofLength: 4096); h.closeFile() }
            do { return (try receive(f, a.status, head), nil) } catch { return (nil, error) }
        }

        func send(_ r: URLRequest) -> ElvisResponse {
            return answer(record(r))
        }

        private func record(_ r: URLRequest) -> Sent {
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
            return s
        }

        func count(_ service: String) -> Int { lock.lock(); defer { lock.unlock() }; return sent.filter { $0.service == service }.count }
        var total: Int { lock.lock(); defer { lock.unlock() }; return sent.count }
        func reset() { lock.lock(); sent = []; uploads = []; lock.unlock() }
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
    /// A file that is there to read, standing for one Elvis sends (this program itself); and its size.
    static let anyFile: String = Bundle.main.executablePath ?? CommandLine.arguments[0]
    /// The download stand-in answers the next download "not logged in" once (T-ELVIS-76).
    static var relogTest = false
    static var anySize: Int64 { var e: Int32 = 0; return Sys.lstatInfo(anyFile, &e)?.size ?? -1 }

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
        var create: (Sent) -> ElvisResponse = { (s: Sent) -> ElvisResponse in
            let md: [String: Any] = ["assetPath": s.query["assetPath"] ?? "", "fileSize": ["value": 10] as [String: Any]]
            let answer: [String: Any] = ["id": "NEW1", "metadata": md]
            return ElvisSelfTest.json(answer)
        }
        var write: (Sent) -> ElvisResponse = { (s: Sent) -> ElvisResponse in
            let answer: [String: Any] = [s.query["path"] ?? "x": "created"]
            return ElvisSelfTest.json(answer)
        }
        var download: (Sent) -> (status: Int, file: String?) = { _ in (404, nil) }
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
                case "create": return self.create(s)
                case "createFolder", "createRelation": return self.write(s)
                default: return ElvisSelfTest.json([String: Any]())
                }
            }
            fake.downloadFile = { [unowned self] (s: Sent) -> (status: Int, file: String?) in
                self.lock.lock(); let ok = s.auth == "Bearer " + self.valid; self.lock.unlock()
                if !ok { return (status: 401, file: ElvisSelfTest.anyFile as String?) }
                return self.download(s)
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
        writes()
        downloads()
        plans()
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
        check("T-ELVIS-1", "PhotoLab's Elvis services: apilogin, logout, profile, search, browse; to add only create, createFolder, createRelation (alpha.141)",
              ElvisClient.allowedServices == ["apilogin", "logout", "profile", "search", "browse"]
                && ElvisClient.postServices == ["apilogin", "logout"]
                && ElvisClient.writeServices == ["create", "createFolder", "createRelation"]
                && ["filereplacepolicy", "folderreplacepolicy", "overwrite", "async", "id", "autorename"].allSatisfy { ElvisClient.refusedWriteParams.contains($0) },
              safety: true)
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
            if q == "relatedTo:A1" {
                return ElvisSelfTest.json(["totalHits": 2, "hits": [self.hit("R1", "/Zone/Job/Layout/DSC_0001.psd"), self.hit("R2", "/Zone/Out/DSC_0001.jpg")]])
            }
            if q.hasPrefix("id:(") {
                let ids = q.dropFirst(4).dropLast().components(separatedBy: " OR ")
                return ElvisSelfTest.json(["totalHits": ids.count, "hits": ids.map { ["id": $0, "metadata": ["assetPath": "/Zone/Big/x", "description": "d"]] as [String: Any] }])
            }
            if q == "ancestorPaths:\"/Zone/Speech\"" {              // alpha.172: everything below, for Test on Finished Jobs
                let start = Int(s.query["start"] ?? "0") ?? 0, num = Int(s.query["num"] ?? "0") ?? 0
                let hits = (start..<min(start + num, 450)).map { (i: Int) -> [String: Any] in
                    self.hit("S\(i)", "/Zone/Speech/Cam\(i % 2)/_DSC\(1000 + i).NEF", ["created": ["value": 1_700_000_000_000 + i * 1000] as [String: Any],
                                                                                      "rating": ["value": i % 4] as [String: Any]])
                }
                return ElvisSelfTest.json(["totalHits": 450, "hits": hits])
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
              names == ["Best.collection", "DSC_0001.NEF", "DSC_0002.NEF", "DSC_0003.NEF", "DSC_0004.NEF", "Selects"] && l.error == nil, "\(names) \(l.status)")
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
        let below = cat.allBelow(ElvisCatalog.virtualPath("/Zone/Speech")), members = cat.allBelow(col), whole = cat.allBelow(ElvisCatalog.root)
        let belowAsked = Set(srv.fake.sent.map { $0.service })
        check("T-ELVIS-93", "Test on Finished Jobs: everything below a folder, page by page, with Elvis's capture time and rating; a collection's members; never all of Elvis; only searches",
              below.entries.count == 450 && below.problem == nil && below.captured[ElvisCatalog.virtualPath("/Zone/Speech/Cam1/_DSC1003.NEF")] == 1_700_000_003
                && below.stars[ElvisCatalog.virtualPath("/Zone/Speech/Cam1/_DSC1003.NEF")] == 3 && below.stars[ElvisCatalog.virtualPath("/Zone/Speech/Cam0/_DSC1004.NEF")] == nil
                && members.entries.count == 2 && whole.entries.isEmpty && whole.problem != nil && belowAsked == ["search"],
              "\(below.entries.count) \(below.problem ?? "") \(members.entries.count) \(belowAsked)")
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
        check("T-ELVIS-66", "Relations: one search relatedTo:<bare id> by name (Elvis's relation syntax), read-only; a folder has none (Elvis not asked)",
              rel.entries.map { $0.name } == ["DSC_0001.psd", "DSC_0001.jpg"] && rel.status == "2 related assets" && relAsked.count == 1
                && relAsked[0].query["sort"] == "filename" && ElvisCatalog.relationsQuery("a\"b") == nil
                && ElvisCatalog.relationsQuery("x OR *:*") == nil && ElvisCatalog.relationsQuery("Ab-9_z") == "relatedTo:Ab-9_z"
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

    // MARK: Adding to Elvis (alpha.141)

    private func writes() {
        let srv = Server()
        guard let c = loggedIn(srv) else { check("T-ELVIS-5", "stand-in login", false); return }
        var taken: Set<String> = ["/Zone/Job/DSC_0001.NEF", "/Zone/Job/Best.collection"]
        srv.search = { (s: Sent) -> ElvisResponse in
            let q = s.query["q"] ?? ""
            if q.hasPrefix("assetPath:\"") {
                let p = String(q.dropFirst("assetPath:\"".count).dropLast())
                var hits: [Any] = []
                if taken.contains(p) { hits.append(["id": "X", "metadata": ["assetPath": p]] as [String: Any]) }
                let answer: [String: Any] = ["totalHits": hits.count, "hits": hits]
                return ElvisSelfTest.json(answer)
            }
            if q == "id:COL" { return ElvisSelfTest.json(["totalHits": 1, "hits": [["id": "COL", "metadata": ["assetDomain": "container", "assetPath": "/Z/Best.collection"]] as [String: Any]]]) }
            if q == "id:A9" { return ElvisSelfTest.json(["totalHits": 1, "hits": [["id": "A9", "metadata": ["assetDomain": "image", "assetPath": "/Z/a.jpg"]] as [String: Any]]]) }
            if q.hasPrefix("parentContainerIds:\"COL\" AND id:(") { return ElvisSelfTest.json(["totalHits": 1, "hits": [["id": "A1", "metadata": ["assetPath": "/Z/a1.jpg"]] as [String: Any]]]) }
            return ElvisSelfTest.json(["totalHits": 0, "hits": [Any]()])
        }
        srv.fake.reset()
        var refused = 0
        do { _ = try c.createAsset(file: ElvisSelfTest.anyFile, size: ElvisSelfTest.anySize, at: "/Zone/Job/DSC_0001.NEF") } catch let e as ElvisError where e.kind == .blocked && e.code == 409 { refused += 1 } catch {}
        do { _ = try c.createCollection("/Zone/Job/Best.collection") } catch let e as ElvisError where e.kind == .blocked { refused += 1 } catch {}
        check("T-ELVIS-5", "adding to Elvis never goes over an asset that is there: the path is asked first and nothing is sent",
              refused == 2 && srv.fake.count("create") == 0 && srv.fake.uploads.isEmpty, safety: true, "refused \(refused), creates \(srv.fake.count("create"))")

        srv.fake.reset()
        var blocked = 0
        for p in ["/", "/Zone/../Etc", "/Zone//Job", "Zone/Job", "/Zone/Job/", "/Zone/./Job"] {
            do { try c.createFolder(p) } catch let e as ElvisError where e.kind == .blocked { blocked += 1 } catch {}
        }
        do { _ = try c.createAsset(file: ElvisSelfTest.anyFile, size: 1, at: "/Zone/Job/x.collection") } catch let e as ElvisError where e.kind == .blocked { blocked += 1 } catch {}
        let none = srv.fake.total == 0
        try? c.createFolder("/Zone/Job/New")
        let made = try? c.createAsset(file: ElvisSelfTest.anyFile, size: ElvisSelfTest.anySize, at: "/Zone/Job/New/DSC_0009.NEF")
        let col = try? c.createCollection("/Zone/Job/Picks.collection")
        let writes = srv.fake.sent.filter { ElvisClient.writeServices.contains($0.service) }
        let keysOK = writes.allSatisfy { w in w.method == "POST" && w.query.keys.allSatisfy { !ElvisClient.refusedWriteParams.contains($0.lowercased()) } }
        let up = srv.fake.uploads.first
        check("T-ELVIS-6", "writes: bad paths refused before sending; only POSTs with no replace policy, overwrite, async or id; a collection only at .collection",
              blocked == 7 && none && keysOK && writes.map { $0.service } == ["createFolder", "create", "create"]
                && writes[1].query["assetPath"] == "/Zone/Job/New/DSC_0009.NEF" && writes[2].query["assetType"] == "collection",
              safety: true, "blocked \(blocked), writes \(writes.map { $0.service })")
        check("T-ELVIS-69", "upload: one streamed multipart create (the file part only; the size Elvis holds read back), after the path (and the session) is checked",
              made?.id == "NEW1" && made?.size == 10 && up.map { $0.length > ElvisSelfTest.anySize && $0.length < ElvisSelfTest.anySize + 1000 } == true
                && (up?.head.contains("name=\"Filedata\"; filename=\"DSC_0009.NEF\"") ?? false) && srv.fake.count("search") >= 1 && col == "NEW1",
              "\(made.map { "\($0)" } ?? "nil"), \(up?.length ?? -1)")

        srv.fake.reset()
        let added = try? c.addToCollection("COL", assets: ["A1", "A2", "A2"])
        let rel = srv.fake.sent.filter { $0.service == "createRelation" }
        var notCol = false
        do { _ = try c.addToCollection("A9", assets: ["A2"]) } catch let e as ElvisError where e.kind == .blocked { notCol = true } catch {}
        var badID = false
        do { _ = try c.addToCollection("COL", assets: ["A2 OR *:*"]) } catch let e as ElvisError where e.kind == .blocked { badID = true } catch {}
        check("T-ELVIS-7", "add to collection: only a \u{201C}contains\u{201D} relation from a collection Elvis confirms; members already in it left alone; nothing else sent",
              added == 1 && rel.count == 1 && rel[0].query["relationType"] == "contains" && rel[0].query["target1Id"] == "COL" && rel[0].query["target2Id"] == "A2"
                && notCol && badID && srv.fake.sent.filter { $0.service == "createRelation" }.count == 1,
              safety: true, "added \(added ?? -1), relations \(rel.count)")
        taken.removeAll()
        srv.endSession()
        srv.fake.reset()
        let again = try? c.createAsset(file: ElvisSelfTest.anyFile, size: ElvisSelfTest.anySize, at: "/Zone/Job/New/DSC_0010.NEF")
        check("T-ELVIS-75", "a write into an ended session: one login, then the request once more",
              again?.id == "NEW1" && srv.fake.count("apilogin") == 1, "\(srv.fake.sent.map { $0.service })")
    }

    private func downloads() {
        let srv = Server()
        guard let c = loggedIn(srv) else { check("T-ELVIS-8", "stand-in login", false); return }
        let size = ElvisSelfTest.anySize
        func hit(_ id: String, archived: String, url: String, size: Int64) -> [String: Any] {
            return ["id": id, "originalUrl": url, "metadata": ["assetPath": "/Z/\(id).jpg", "filename": "\(id).jpg", "fileSize": ["value": size] as [String: Any],
                                                                "cf_Archived": archived, "assetDomain": "image"] as [String: Any]]
        }
        srv.search = { (s: Sent) -> ElvisResponse in
            switch s.query["q"] ?? "" {
            case "id:Z1": return ElvisSelfTest.json(["totalHits": 1, "hits": [hit("Z1", archived: "true", url: "/file/Z1/*/Z1.jpg", size: size)]])
            case "id:Z2": return ElvisSelfTest.json(["totalHits": 1, "hits": [hit("Z2", archived: "", url: "http://elvis.example.org/file/Z2/*/Z2.jpg?_=1", size: size)]])
            case "id:Z3": return ElvisSelfTest.json(["totalHits": 1, "hits": [hit("Z3", archived: "", url: "http://other.example.org/file/Z3/*/Z3.jpg", size: size)]])
            case "id:Z4": return ElvisSelfTest.json(["totalHits": 1, "hits": [hit("Z4", archived: "", url: "/preview/Z4/*/Z4.jpg", size: size)]])
            case "id:Z5": return ElvisSelfTest.json(["totalHits": 1, "hits": [hit("Z5", archived: "", url: "/file/Z5/*/Z5.jpg", size: 7)]])
            case "id:Z6": return ElvisSelfTest.json(["totalHits": 1, "hits": [hit("Z6", archived: "", url: "/file/OTHER/*/Z6.jpg", size: size)]])
            case "id:P1":
                var h = hit("P1", archived: "", url: "/file/P1/*/P1.jpg", size: size)
                h["previewUrl"] = "http://elvis.example.org/preview/P1/previews/maxWidth_1600_maxHeight_1600.jpg/*/P1.jpg?_=3"
                return ElvisSelfTest.json(["totalHits": 1, "hits": [h]])
            case "id:P2":
                var h = hit("P2", archived: "true", url: "/file/P2/*/P2.jpg", size: size)
                h["previewUrl"] = "http://elvis.example.org/preview/P2/previews/maxWidth_1600_maxHeight_1600.jpg/*/P2.jpg?_=3"
                return ElvisSelfTest.json(["totalHits": 1, "hits": [h]])
            default: return ElvisSelfTest.json(["totalHits": 0, "hits": [Any]()])
            }
        }
        var firstAsk = true
        srv.download = { (_: Sent) -> (status: Int, file: String?) in
            if firstAsk && ElvisSelfTest.relogTest { firstAsk = false; return (status: 401, file: ElvisSelfTest.anyFile as String?) }
            return (status: 200, file: ElvisSelfTest.anyFile as String?)
        }
        var delivered: [String] = []
        let deliver: (String, String, Int64) throws -> String = { _, name, _ in delivered.append(name); return "/Volumes/Share/Job/" + name }
        srv.fake.reset()
        var archivedRefused = false
        do { _ = try c.downloadOriginal(id: "Z1", archivedField: "cf_Archived", deliver: deliver) } catch let e as ElvisError {
            archivedRefused = e.kind == .blocked && e.message == "This asset is archived. You need to restore it first."
        } catch {}
        var noField = false
        do { _ = try c.downloadOriginal(id: "Z2", archivedField: "", deliver: deliver) } catch let e as ElvisError where e.kind == .setup { noField = true } catch {}
        var wrongPlace = 0
        for id in ["Z3", "Z4", "Z6"] {
            do { _ = try c.downloadOriginal(id: id, archivedField: "cf_Archived", deliver: deliver) } catch let e as ElvisError where e.kind == .blocked { wrongPlace += 1 } catch {}
        }
        let fileAsks = srv.fake.sent.filter { $0.path.hasPrefix("/file/") }.count
        check("T-ELVIS-8", "downloads: an asset Elvis says is archived is never asked for (\u{201C}restore it first\u{201D}); none without the archived field; never another address than this server's /file/<id>/",
              archivedRefused && noField && wrongPlace == 3 && fileAsks == 0 && delivered.isEmpty
                && !srv.fake.sent.contains { $0.service == "search" && ($0.query["q"] ?? "").isEmpty },
              safety: true, "archived \(archivedRefused), no field \(noField), wrong place \(wrongPlace), asked \(fileAsks)")
        // alpha.149: big previews (the preview's zoom)
        srv.fake.reset()
        var archivedBig = false
        do { _ = try c.bigPreview(id: "P2", archivedField: "cf_Archived", px: 6000) } catch let e as ElvisError where e.kind == .blocked && e.code == 423 { archivedBig = true } catch {}
        var noFieldBig = false
        do { _ = try c.bigPreview(id: "P1", archivedField: "", px: 6000) } catch let e as ElvisError where e.kind == .setup { noFieldBig = true } catch {}
        let previewAsks = srv.fake.sent.filter { $0.path.hasPrefix("/preview/") }.count
        let big = try? c.bigPreview(id: "P1", archivedField: "cf_Archived", px: 6000)
        let bigAsk = srv.fake.sent.filter { $0.path.hasPrefix("/preview/") }
        check("T-ELVIS-82", "big previews: never asked for an archived asset (asked fresh: Elvis would read the tape); none without the archived field; otherwise Elvis's preview at the picture's size",
              archivedBig && noFieldBig && previewAsks == 0 && big != nil && bigAsk.count == 1
                && bigAsk[0].path.contains("maxWidth_6000_maxHeight_6000_quality_100")
                && ElvisClient.sizedPreviewAddress("/preview/X/previews/maxWidth_1600_maxHeight_1600.jpg", px: 20000) == "/preview/X/previews/maxWidth_7680_maxHeight_7680_quality_100.jpg"
                && ElvisClient.sizedPreviewAddress("/preview/X/x.jpg", px: 3000) == nil,
              safety: true, "archived \(archivedBig), no field \(noFieldBig), asked \(previewAsks), then \(bigAsk.map { $0.path })")
        var badSize = false
        do { _ = try c.downloadOriginal(id: "Z5", archivedField: "cf_Archived", deliver: deliver) } catch let e as ElvisError where e.kind == .server { badSize = true } catch {}
        check("T-ELVIS-9", "downloads: a file that is not exactly the size Elvis gives is never saved (an error page in its place included)",
              badSize && delivered.isEmpty, safety: true)
        srv.fake.reset()
        ElvisSelfTest.relogTest = true
        let placed = try? c.downloadOriginal(id: "Z2", archivedField: "cf_Archived", deliver: deliver)
        ElvisSelfTest.relogTest = false
        let asked = srv.fake.sent.filter { $0.path.hasPrefix("/file/") }
        check("T-ELVIS-76", "download: the state asked fresh, the size checked, handed to the file layer once; an ended session logs in once and asks again",
              placed == "/Volumes/Share/Job/Z2.jpg" && delivered == ["Z2.jpg"] && asked.count == 2 && asked.allSatisfy { $0.method == "GET" }
                && srv.fake.count("apilogin") >= 1,
              "\(placed ?? "nil"), delivered \(delivered), file asks \(asked.count)")
    }

    private func plans() {
        typealias N = ElvisUploadPlan.Node
        let tree: [String: [N]] = [
            "/Vol/Job/Shoot": [N(name: "A.NEF", isDir: false, size: 100), N(name: "A.xmp", isDir: false, size: 2), N(name: ".DS_Store", isDir: false),
                               N(name: "Sub", isDir: true), N(name: "link.jpg", isDir: false, isLink: true), N(name: ".hidden", isDir: true)],
            "/Vol/Job/Shoot/Sub": [N(name: "B.jpg", isDir: false, size: 50)],
        ]
        let p1 = ElvisUploadPlan.make(dragged: [("/Vol/Job/Shoot", N(name: "Shoot", isDir: true)), ("/Vol/Job/C.jpg", N(name: "C.jpg", isDir: false, size: 5)),
                                                ("/Vol/Job/C.xmp", N(name: "C.xmp", isDir: false, size: 1)), ("/Vol/Other/C.jpg", N(name: "C.jpg", isDir: false, size: 5))],
                                      into: "/Zone/In", children: { tree[$0] }, sidecarFor: { $0.hasSuffix("A.NEF") ? "/Vol/Job/Shoot/A.xmp" : nil })
        let p2 = ElvisUploadPlan.make(dragged: [("/Vol/Job/A.xmp", N(name: "A.xmp", isDir: false, size: 2))], into: "/Zone/In",
                                      children: { _ in nil }, sidecarFor: { _ in nil })
        check("T-ELVIS-70", "upload plan: folders made parents first; XMPs only when dragged on their own; hidden files and links stay; a RAW knows its sidecar; one name once",
              p1.folders == ["/Zone/In/Shoot", "/Zone/In/Shoot/Sub"]
                && p1.items.map { $0.assetPath } == ["/Zone/In/Shoot/A.NEF", "/Zone/In/Shoot/Sub/B.jpg", "/Zone/In/C.jpg"]
                && p1.items[0].sidecar == "/Vol/Job/Shoot/A.xmp" && p1.items[2].sidecar == nil
                && p1.sidecarsLeftOut.sorted() == ["/Vol/Job/C.xmp", "/Vol/Job/Shoot/A.xmp"] && p1.hiddenLeftOut == 2
                && p1.linksLeftOut == ["/Vol/Job/Shoot/link.jpg"] && p1.sameNameLeftOut == ["/Vol/Other/C.jpg"] && p1.totalBytes == 155
                && p2.items.map { $0.assetPath } == ["/Zone/In/A.xmp"],
              "\(p1.items.map { $0.assetPath }) / \(p1.folders) / \(p1.sidecarsLeftOut)")
        var p3 = p1
        let skipped = p3.takeOut(existing: ["/zone/in/c.jpg"])
        check("T-ELVIS-71", "upload plan: what Elvis has already is taken out (case aside), never sent",
              skipped.map { $0.local } == ["/Vol/Job/C.jpg"] && p3.items.count == 2)
        let raw: [String: Any] = ["XMP-dc:Subject": ["a"], "XMP-xmp:Rating": 3, "XMP-x:XMPToolkit": "old"]
        check("T-ELVIS-72", "a newer sidecar with other values is embedded into its RAW first; an older one or one with the same values is not",
              ElvisUploadPlan.sidecarNeedsEmbedding(raw: raw, sidecar: ["XMP-xmp:Rating": 5, "XMP-x:XMPToolkit": "new"], sidecarNewer: true)
                && !ElvisUploadPlan.sidecarNeedsEmbedding(raw: raw, sidecar: ["XMP-xmp:Rating": 5], sidecarNewer: false)
                && !ElvisUploadPlan.sidecarNeedsEmbedding(raw: raw, sidecar: ["XMP-xmp:Rating": 3, "XMP-dc:Subject": ["a"], "XMP-x:XMPToolkit": "new",
                                                                             "XMP-xmp:MetadataDate": "x"], sidecarNewer: true)
                && ElvisUploadPlan.sidecarNeedsEmbedding(raw: [:], sidecar: ["XMP-dc:Description": "d"], sidecarNewer: true))
        let f = [ElvisField(name: "id", category: "", description: "", editable: false, multivalue: false, datatype: "text", fileFields: true, predefined: [],
                            tags: ["IFD0:ElvisID", "XMP-elvis:ElvisID", "xmpMeta:elvis:ElvisID"])]
        check("T-ELVIS-73", "a file that came from Elvis is known by the Elvis ID tag of the field definitions",
              ElvisUploadPlan.elvisIDTag(f) == "XMP-elvis:ElvisID" && ElvisUploadPlan.elvisIDTag([]) == "XMP-elvis:ElvisID")
        typealias S = ElvisDownloadPlan.Source
        let d = ElvisDownloadPlan.make([S(path: "a", id: "1", name: "A.jpg", size: 10, archived: false, isAsset: true),
                                        S(path: "b", id: "2", name: "B.jpg", size: 10, archived: true, isAsset: true),
                                        S(path: "c", id: "3", name: "taken.JPG", size: 10, archived: false, isAsset: true),
                                        S(path: "d", id: "4", name: "a.jpg", size: 10, archived: false, isAsset: true),
                                        S(path: "e", id: "5", name: "Folder", size: 0, archived: false, isAsset: false)],
                                       existingNames: ["taken.jpg"])
        check("T-ELVIS-74", "download plan: archived ones never asked for; names taken in the folder (or twice in the selection) set apart; folders not files",
              d.items.map { $0.id } == ["1"] && d.archived.map { $0.id } == ["2"] && d.taken.map { $0.id } == ["3", "4"] && d.notAssets == 1 && d.totalBytes == 10)
        let body = ElvisUploadBody(file: "/x", name: "a\"b.jpg", size: 1000, boundary: "BND")
        let head = String(decoding: body.head, as: UTF8.self)
        check("T-ELVIS-77", "upload body: one Filedata part, a safe file name, the length known before sending",
              head == "--BND\r\nContent-Disposition: form-data; name=\"Filedata\"; filename=\"a_b.jpg\"\r\nContent-Type: application/octet-stream\r\n\r\n"
                && String(decoding: body.tail, as: UTF8.self) == "\r\n--BND--\r\n" && body.length == Int64(body.head.count) + 1000 + Int64(body.tail.count),
              head)
    }

    private func toolsState() {
        let known = ["metadata", "relations", "print"]
        check("T-ELVIS-67", "Elvis Tools: open tools kept in the strip's order, unknown and doubled ones dropped, one toggles open and shut",
              ElvisToolsState.parse("print, metadata,bogus,print", known: known) == ["metadata", "print"]
                && ElvisToolsState.toggled(["print"], "relations", known: known) == ["relations", "print"]
                && ElvisToolsState.toggled(["metadata", "print"], "metadata", known: known) == ["print"]
                && ElvisToolsState.encode(["print", "metadata"], known: known) == "metadata,print" && ElvisToolsState.parse("", known: known).isEmpty)
        let pins = ["description", "keywords", "cameraModel"]
        let long = (0..<60).map { "/Zone/Job/A long folder name for a shoot/Selects/IMG_\($0)_with_a_long_retouch_name.tif" }
        let chunks = ElvisCatalog.queryChunks(long)
        let short = ElvisCatalog.queryChunks((0..<120).map { "id\($0)" })
        check("T-ELVIS-80", "a search question stays short enough for Elvis's web server (HTTP 431 otherwise): split by length as well as by count",
              chunks.count > 2 && chunks.allSatisfy { c in c.reduce(0) { $0 + $1.utf8.count + 6 } <= 1500 } && chunks.flatMap { $0 } == long
                && short.map { $0.count } == [50, 50, 20] && ElvisCatalog.queryChunks([String(repeating: "x", count: 3000)]).count == 1
                && ElvisCatalog.queryChunks([]).isEmpty, "\(chunks.map { $0.count })")
        let sq = ElvisCatalog.sherlockQuery(["originalDocumentId": "xmp.did:AB12", "documentId": "uuid:CD34", "referencedDocumentIds": ["xmp.did:AB12", "bad id OR *:*"],
                                             "baseName": "DSC_0001", "parentContainerIds": [["value": "COL1"]] as [Any], "created": ["value": 1700000000000] as [String: Any]])
        check("T-ELVIS-83", "Sherlock: the Elvis Browser's query - document ids (last part, wildcard), base name, collections, capture time; odd ids left out",
              sq == "originalDocumentId:(*AB12 OR *CD34) OR documentId:(*AB12 OR *CD34) OR derivedFromOriginalDocumentId:(*AB12 OR *CD34) OR derivedFromDocumentId:(*AB12 OR *CD34) OR referencedDocumentIds:(*AB12 OR *CD34) OR baseName:\"DSC_0001\" OR id:(COL1) OR created:1700000000000"
                && ElvisCatalog.sherlockQuery(["filename": "x.jpg"]) == nil, sq ?? "nil")
        check("T-ELVIS-84", "upload paths: a name with an invisible control character is allowed (Elvis takes it); NUL, empty, . and .. parts are not, and the reason is named",
              ElvisClient.isCreatablePath("/Zone/Job/Report\r.pdf") && ElvisClient.isCreatablePath("/Zone/Job/a\tb.pdf")
                && ElvisClient.pathProblem("/Zone//x") != nil && ElvisClient.pathProblem("/Zone/../x") != nil && ElvisClient.pathProblem("/Zone/a\u{0}b") != nil
                && ElvisClient.pathProblem("/") != nil && ElvisClient.visible("a\rb.pdf") == "a[U+000D]b.pdf", safety: true)
        // alpha.150: the archive service (restores from tape)
        var asked: [URLRequest] = []
        let svc = ArchiveService(base: "http://archive.example.org:8080/", send: { r in
            asked.append(r)
            if r.url?.path == "/api/archive/restoreList" {
                return (200, Data("[{\"elvisID\":\"A1\",\"user\":\"u\",\"status\":0,\"modified\":5},{\"elvisID\":\"A1\",\"status\":1,\"modified\":9},{},{\"elvisID\":\"B2\",\"modified\":7}]".utf8), nil)
            }
            return (200, Data("ok".utf8), nil)
        })
        let down = ArchiveService(base: "http://archive.example.org:8080", send: { _ in (0, Data(), "could not connect") })
        var downMessage = ""
        do { _ = try down?.restoreList() } catch let e as ArchiveError { downMessage = e.message } catch {}
        let list = (try? svc?.restoreList()) ?? nil
        let latest = ArchiveService.latestStatus(list ?? [])
        _ = try? svc?.restore(ids: ["A1", "B2"], user: "someone")
        let restoreAsk = asked.last?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        var badIDs = false
        do { _ = try svc?.restore(ids: ["A1 OR *:*"], user: "u") } catch is ArchiveError { badIDs = true } catch {}
        check("T-ELVIS-85", "archive service: the restore list read (padding left out, newest first, each asset's latest status); a restore request is exactly elvisId, userId, withCredentials=false; odd ids never sent; an unreachable service answers in words",
              list?.map { $0.elvisID } == ["A1", "B2", "A1"] && latest["A1"] == .some(1) && latest["B2"] == .some(nil)
                && restoreAsk?.path == "/api/archive/restore" && restoreAsk?.queryItems?.map { "\($0.name)=\($0.value ?? "")" } == ["elvisId=A1,B2", "userId=someone", "withCredentials=false"]
                && badIDs && downMessage.hasPrefix("Can't reach the archive service")
                && ArchiveService(base: "ftp://x") == nil && ArchiveService(base: "not an address") == nil,
              safety: true, "\(list?.map { $0.elvisID } ?? []) / \(downMessage)")
        // alpha.151: the tape library's queue - read loosely (StorNext's layouts differ), users from the restore list
        let camel = Data("{\"queue\":{\"requests\":[{\"requestId\":\"177213\",\"requestState\":\"copy\",\"queuePos\":1,\"mediaId\":\"000123\",\"totalFiles\":40,\"filesCopied\":12,\"filesFailed\":0,\"totalDataSize\":1000,\"dataCopied\":300,\"runTime\":\"00:12:03\",\"startTime\":1700000000}]}}".utf8)
        let lower = Data("{\"queuelist\":[{\"requestid\":\"9\",\"requesttype\":\"Retrieve\",\"state\":\"READY\",\"positioninqueue\":4}],\"moverprogresslist\":[{\"requestid\":\"9\",\"totalfiles\":\"3\",\"filescopied\":\"1\",\"runtime\":\"00:00:03\"}]}".utf8)
        let q1 = (try? TapeQueue.parse(camel)) ?? []
        let q2 = (try? TapeQueue.parse(lower)) ?? []
        var e1 = RestoreEntry(elvisID: "A1", user: "ann", status: 0, modified: 1); e1.jobRef = "177213"
        var e2 = RestoreEntry(elvisID: "A2", user: "bob", status: 0, modified: 1); e2.mediaLocation = "000123"
        var e3 = RestoreEntry(elvisID: "A3", user: "cy", status: 0, modified: 1); e3.jobRef = "5"
        check("T-ELVIS-87", "tape queue: either StorNext layout read (one job per request id, fields in either spelling); who waits on it from the restore list; status words",
              q1.count == 1 && q1[0].state == "COPY" && q1[0].media == "000123" && q1[0].filesCopied == 12 && q1[0].totalFiles == 40 && q1[0].dataCopied == 300
                && q1[0].users([e1, e2, e3]) == ["ann", "bob"] && q2.count == 1 && q2[0].state == "READY" && q2[0].position == "4" && q2[0].filesCopied == 1
                && q2[0].totalFiles == 3 && q2[0].requestType == "Retrieve"
                && RestoreEntry.label(nil) == "Submitted" && RestoreEntry.label(2) == "Missing Media" && RestoreEntry.label(3) == "No Media"
                && TapeQueue.url("https://tapes.example.org/")?.absoluteString == "https://tapes.example.org/sws/v2/report/fsqueue/status?format=json"
                && TapeQueue.url("ftp://x") == nil, "\(q1.map { $0.requestID }) \(q2.map { $0.requestID })")
        // alpha.154: the Elvis bar's filters (Search for, stars, No Vault) - what is added to each question
        var ef = ElvisFilter()
        let none = ef.query(vault: "/Vault")
        ef.kind = 1; ef.stars = 3
        let some = ef.query(vault: "/Vault")
        ef.exactStars = true; ef.noVault = true
        let all = ef.query(vault: "/Vault/")
        let noVaultSet = ef.query(vault: "")
        ef.kind = 99; ef.stars = 9; ef.exactStars = false; ef.noVault = false
        let odd = ef.query(vault: "/Vault")
        check("T-ELVIS-88", "Elvis bar filters: kind, stars (N or more / exactly N), No Vault (only with a vault folder set) added to the question with AND; nothing added when off",
              none == "" && some == "assetDomain:image AND rating:[3 TO 5]"
                && all == "assetDomain:image AND rating:3 AND NOT ancestorPaths:\"/Vault\"" && noVaultSet == "assetDomain:image AND rating:3" && odd == ""
                && ElvisFilter.and("folderPath:\"/A\"", "") == "folderPath:\"/A\""
                && ElvisFilter.and("folderPath:\"/A\"", "rating:5") == "(folderPath:\"/A\") AND rating:5"
                && ElvisFilter.and("*:*", "NOT ancestorPaths:\"/V\"") == "*:* AND NOT ancestorPaths:\"/V\""
                && ElvisFilter.kinds.count == 7 && ElvisFilter().showsCollections && !ElvisFilter(kind: 1, stars: 0, exactStars: false, noVault: false).showsCollections,
              "\(some) | \(all)")
        // alpha.155: Compare Trees with an Elvis side - read by its own reader; by name, or name and size; never dates
        func fe(_ n: String, _ dir: String, _ size: Int64, _ mod: Double, folder: Bool = false) -> FileEntry {
            return FileEntry(name: n, path: dir + "/" + n, kind: folder ? .directory : .file, size: folder ? -1 : size, modified: mod, created: 0,
                             isHidden: false, linkToDirectory: false, device: 0, inode: 0, permissions: 0o444)
        }
        let driveTree: [String: [FileEntry]] = ["/D": [fe("a.jpg", "/D", 10, 1), fe("b.jpg", "/D", 20, 1), fe("Sub", "/D", 0, 0, folder: true), fe("New", "/D", 0, 0, folder: true)],
                                                "/D/Sub": [fe("c.jpg", "/D/Sub", 5, 1)]]
        let elvisTree: [String: [FileEntry]] = ["/E": [fe("a.jpg", "/E", 10, 999), fe("b.jpg", "/E", 21, 999), fe("z.jpg", "/E", 1, 1), fe("Sub", "/E", 0, 0, folder: true)],
                                                "/E/Sub": []]
        func reader(_ t: [String: [FileEntry]]) -> (String) -> FolderReadResult {
            return { p in var r = FolderReadResult(); r.entries = t[p] ?? []; return r }
        }
        let byName = FolderCompare.compare("/D", "/E", recursive: true, checkContents: false, readLeft: reader(driveTree), readRight: reader(elvisTree), sizes: false, dates: false)
        let bySize = FolderCompare.compare("/D", "/E", recursive: true, checkContents: false, readLeft: reader(driveTree), readRight: reader(elvisTree), sizes: true, dates: false)
        func st(_ r: CompareResult, _ p: String) -> CompareStatus? { return r.rows.first { $0.relPath == p }?.status }
        var p1 = ElvisUploadPlan(); p1.items = [ElvisUploadPlan.Item(local: "/D/New/x.jpg", assetPath: "/E/New/x.jpg", size: 3, sidecar: nil)]; p1.folders = ["/E/New"]
        var p2 = ElvisUploadPlan(); p2.items = [ElvisUploadPlan.Item(local: "/D/Sub/c.jpg", assetPath: "/E/Sub/c.jpg", size: 5, sidecar: nil)]; p2.folders = ["/E/New"]; p2.hiddenLeftOut = 2
        let mp = ElvisUploadPlan.merged([p1, p2])
        check("T-ELVIS-89", "Compare Trees drive-Elvis: by name (dates never; size only if asked), a folder only on the drive listed once, inside folders compared; Upload Missing's plans merged into one",
              st(byName, "a.jpg") == .same && st(byName, "b.jpg") == .same && st(bySize, "b.jpg") == .different && st(bySize, "a.jpg") == .same
                && st(byName, "z.jpg") == .onlyRight && st(byName, "New") == .onlyLeft && st(byName, "Sub/c.jpg") == .onlyLeft
                && byName.rows.filter { $0.relPath.hasPrefix("New/") }.isEmpty
                && mp.items.count == 2 && mp.folders == ["/E/New"] && mp.hiddenLeftOut == 2 && mp.totalBytes == 8,
              "\(byName.rows.map { "\($0.relPath)=\($0.status.rawValue)" })")
        // alpha.167 (user): changes in Elvis - only update and move, only their own parameters, never replacing; the
        // field rules (definitions, editable, system fields, the archived flag, file fields on tape) and the suffix rename
        func changeRefused(_ svc: String, _ p: [(String, String)]) -> Bool {
            do { try ElvisClient.checkChange(svc, p); return false } catch { return true }
        }
        let changeOK = !changeRefused("update", [("id", "A1b-2"), ("metadata", "{}")])
            && !changeRefused("move", [("source", "/F/a.jpg"), ("target", "/F/a_X Appd.jpg"), ("fileReplacePolicy", "THROW_EXCEPTION"), ("folderReplacePolicy", "THROW_EXCEPTION")])
            && changeRefused("update", [("id", "A1"), ("assetPath", "/x")]) && changeRefused("update", [("id", "bad id!"), ("metadata", "{}")])
            && changeRefused("update", [("metadata", "{}")])
            && changeRefused("move", [("source", "/a"), ("target", "/b"), ("fileReplacePolicy", "OVERWRITE"), ("folderReplacePolicy", "THROW_EXCEPTION")])
            && changeRefused("move", [("source", "/a"), ("target", "/b")]) && changeRefused("remove", [("id", "A1")])
            && changeRefused("copy", [("source", "/a"), ("target", "/b")]) && changeRefused("updatebulk", [("q", "*:*")])
        check("T-ELVIS-90", "changes: only update(id, metadata) and move(source, target, refusing to replace); anything else refused before sending",
              changeOK && ElvisClient.changeServices == ["update", "move"], safety: true)

        let fText = ElvisField(name: "cf_Status", category: "C", description: "", editable: true, multivalue: false, datatype: "text",
                               fileFields: false, predefined: [], tags: [])
        let fFile = ElvisField(name: "headline", category: "C", description: "", editable: true, multivalue: false, datatype: "text",
                               fileFields: true, predefined: [], tags: ["XMP-photoshop:Headline"])
        let fRO = ElvisField(name: "cf_Locked", category: "C", description: "", editable: false, multivalue: false, datatype: "text",
                             fileFields: false, predefined: [], tags: [])
        let defs = ["cf_Status": fText, "headline": fFile, "cf_Locked": fRO, "assetPath": fText, "cf_TruncState": fText]
        let fp = { (n: String, archived: Bool) -> String? in ElvisChanges.fieldProblem(n, defs[n], value: "x", archived: archived, archivedField: "cf_TruncState") }
        let fieldsOK = fp("cf_Status", false) == nil && fp("cf_Status", true) == nil && fp("headline", false) == nil
            && fp("headline", true) != nil && fp("cf_Locked", false) != nil && fp("cf_Unknown", false) != nil
            && fp("assetPath", false) != nil && fp("cf_TruncState", false) != nil && fp("folderPath", false) != nil && fp("filename", false) != nil
            && ElvisChanges.fieldProblem("cf_Status", fText, value: ["a", "b"], archived: false, archivedField: "cf_TruncState") != nil
        let sr = { (o: String, n: String) -> Bool in ElvisChanges.suffixRenameProblem(old: o, new: n) == nil }
        let renameOK = sr("A_123.jpg", "A_123_JD Appd.jpg") && sr("A_123_JD Appd.jpg", "A_123.jpg") && !sr("A_123.jpg", "B_123.jpg")
            && !sr("A_123.jpg", "A_123_x.tif") && !sr("A.jpg", "A/../x.jpg") && !sr("A.jpg", "A.jpg") && !sr("A.jpg", "A" + String(repeating: "x", count: 41) + ".jpg")
            && !sr("A.jpg", "A   .jpg") && !sr("A.jpg", "A\r.jpg")
        check("T-ELVIS-91", "changes: fields only as defined and editable, never Elvis's own or the archived flag, a file field never on a tape asset; renames only a suffix where the asset is",
              fieldsOK && renameOK, safety: true)

        let mdNow: [String: Any] = ["assetPath": "/F/A_1.jpg", "folderPath": "/F", "assetDomain": "image", "fileSize": 100, "cf_Status": "Draft", "cf_TruncState": "true"]
        var iSet = ElvisChanges.Item(id: "A1"); iSet.set = ["cf_Status": "Final"]
        var iFile = ElvisChanges.Item(id: "A1"); iFile.set = ["headline": "x"]
        var iName = ElvisChanges.Item(id: "A1"); iName.name = "A_1_JD Appd.jpg"
        var iRep = ElvisChanges.Item(id: "A1"); iRep.file = "/Volumes/Share/A_1.jpg"; iRep.fileFolder = "/F"
        var iRep2 = ElvisChanges.Item(id: "A1"); iRep2.file = "/Volumes/Share/B.jpg"
        let vd = { (it: ElvisChanges.Item, md: [String: Any]?) in ElvisChanges.verdict(it, md: md, archivedField: "cf_TruncState", fieldDef: { defs[$0] }) }
        var onDisk = mdNow; onDisk["cf_TruncState"] = "false"
        let v1 = vd(iSet, mdNow)
        let verdictOK = v1.why == nil && v1.fields["cf_Status"] == ["Final", "Draft"] && v1.lines.first?.contains("Draft") == true
            && vd(iFile, mdNow).why != nil && vd(iName, mdNow).why != nil && vd(iRep, mdNow).why != nil
            && vd(iFile, onDisk).why == nil && vd(iName, onDisk).why == nil && vd(iName, onDisk).names == ["A_1_JD Appd.jpg", "A_1.jpg"]
            && vd(iRep, onDisk).why == nil && vd(iRep2, onDisk).why != nil && vd(iSet, nil).why != nil
            && ElvisChanges.key(NSNumber(value: 5)) == "5" && ElvisChanges.key(["a", "b"]) == "a\u{1F}b" && ElvisChanges.key(nil) == ""
        check("T-ELVIS-92", "the preflight: each asset as read now; tape assets keep their files and file fields; a Replace only of the same name and folder; what may be written afterwards is the new value or the one there now",
              verdictOK, safety: true)
        typealias A = RestoreDownload.Asset
        let w = A(id: "A1", name: "a.jpg", path: "p", size: 1, state: .waiting, note: "", seenBack: false)
        let r1 = RestoreRules.next(w, status: .some(1), archived: true, destReachable: true)          // done, the flag lags: still waiting
        let r2 = RestoreRules.next(w, status: .some(1), archived: false, destReachable: true)         // back: download
        let r3 = RestoreRules.next(w, status: .some(1), archived: false, destReachable: false)        // back, folder gone
        var seen = w; seen.state = .destinationMissing; seen.seenBack = true
        let r4 = RestoreRules.next(seen, status: .some(1), archived: true, destReachable: true)       // back on tape before downloaded
        let r5 = RestoreRules.next(w, status: .some(3), archived: true, destReachable: true)          // tape not in the machine
        let r6 = RestoreRules.next(w, status: nil, archived: false, destReachable: true)               // online, but no done restore: wait
        check("T-ELVIS-86", "restore and download: back only when the restore is done AND Elvis no longer says archived; a missing folder waits; back on tape before downloaded is shown; other statuses are \u{201C}tape not in the machine\u{201D}",
              !r1.download && r1.state == .waiting && r2.download && r2.seenBack && !r3.download && r3.state == .destinationMissing
                && r4.state == .backOnTape && !r4.download && r5.state == .tapeNotIn && !r6.download && r6.state == .waiting, safety: true)
        check("T-ELVIS-81", "upload speed limit: no limit sends 1 MB pieces; a limit sends a quarter second's worth (16 KB to 1 MB)",
              ElvisUploadBody.pieceSize(rate: 0) == 1 << 20 && ElvisUploadBody.pieceSize(rate: 1_250_000) == 312_500
                && ElvisUploadBody.pieceSize(rate: 10_000) == 16 << 10 && ElvisUploadBody.pieceSize(rate: 100_000_000) == 1 << 20)
        check("T-ELVIS-78", "Metadata pins: pin and unpin; dragged pins land where dropped, only among the pins",
              ElvisMetaPins.toggled(pins, "keywords") == ["description", "cameraModel"] && ElvisMetaPins.toggled(pins, "rating") == pins + ["rating"]
                && ElvisMetaPins.moved(pins, ["cameraModel"], to: 0) == ["cameraModel", "description", "keywords"]
                && ElvisMetaPins.moved(pins, ["description"], to: 3) == ["keywords", "cameraModel", "description"]
                && ElvisMetaPins.moved(pins, ["description"], to: 2) == ["keywords", "description", "cameraModel"]
                && ElvisMetaPins.moved(pins, ["notPinned"], to: 0) == pins)
        let merged = ElvisMetaPins.merge([["a": "x", "b": "1", "c": "same"], ["a": "y", "c": "same"]])
        check("T-ELVIS-79", "Metadata of several assets: one value where they agree, \u{201C}[ multiple values ]\u{201D} where they don't",
              ElvisClient.display(merged["c"]) == "same" && ElvisClient.display(merged["a"]) == ElvisMetaPins.multiple
                && ElvisClient.display(merged["b"]) == ElvisMetaPins.multiple && ElvisMetaPins.merge([]).isEmpty)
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
