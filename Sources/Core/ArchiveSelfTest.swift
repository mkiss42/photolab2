// ArchiveSelfTest.swift
// 1.0.0-alpha.22: --archivetest. Builds a small Find Anything 2.1 library (settings.json, an index with
// photo info and document text, a thumbnail store) and an exported .saindex in PhotoLab's caches,
// exactly in Find Anything's format, then proves that Archives lists, searches and shows thumbnails as
// Find Anything would - and that no index file changes by a single byte (safety).
// The test files are made in memory and written through AppFiles (no SQLite writes to any file).

import Foundation
import CSQLite

final class ArchiveSelfTest {
    let files: AppFiles
    private let report = Report(title: "PhotoLab Archives Self-Test")
    private(set) var passed = 0
    private(set) var failed = 0
    private var failures: [String] = []

    init(files: AppFiles) { self.files = files }

    private func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
        if ok {
            passed += 1
            report.add("PASS \(code) \(what)")
        } else {
            failed += 1
            let line = "FAIL \(code) \(what)" + (detail.isEmpty ? "" : " -- \(detail)")
            failures.append(line)
            report.add(line)
        }
    }

    // MARK: Fixture (in memory, then written by AppFiles)

    /// An SQLite database built in memory; `bytes` is the finished file.
    private final class MemDB {
        private var h: OpaquePointer?
        init?() {
            if sqlite3_open(":memory:", &h) != SQLITE_OK { return nil }
        }
        deinit { sqlite3_close(h) }
        @discardableResult func run(_ sql: String) -> Bool { return sqlite3_exec(h, sql, nil, nil, nil) == SQLITE_OK }
        var lastId: Int { return Int(sqlite3_last_insert_rowid(h)) }
        var bytes: Data? {
            var n: sqlite3_int64 = 0
            guard let p = sqlite3_serialize(h, "main", &n, 0) else { return nil }
            defer { sqlite3_free(p) }
            return Data(bytes: p, count: Int(n))
        }
    }

    private func q(_ s: String) -> String { return "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }

    private static let schema = """
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE dirs(id INTEGER PRIMARY KEY, parent INTEGER, relpath TEXT NOT NULL UNIQUE, mtime REAL, listed REAL);
    CREATE INDEX dirs_parent ON dirs(parent);
    CREATE TABLE files(id INTEGER PRIMARY KEY, dir_id INTEGER NOT NULL, name TEXT NOT NULL, ext TEXT NOT NULL, size INTEGER NOT NULL,
                       mtime REAL NOT NULL, kind INTEGER NOT NULL DEFAULT 0, UNIQUE(dir_id, name));
    CREATE INDEX files_name ON files(name COLLATE NOCASE);
    CREATE INDEX files_mtime ON files(mtime);
    CREATE INDEX files_size ON files(size);
    CREATE INDEX files_ext ON files(ext);
    CREATE TABLE content_state(id INTEGER PRIMARY KEY, size INTEGER, mtime REAL, status TEXT, error TEXT, at REAL);
    CREATE TABLE photo(id INTEGER PRIMARY KEY, size INTEGER, mtime REAL, capture REAL, camera TEXT, lens TEXT, width INTEGER,
                       height INTEGER, rating INTEGER, keywords TEXT, status TEXT, sidecar_mtime REAL);
    CREATE VIRTUAL TABLE pfts USING fts5(path, tokenize='trigram', content='', contentless_delete=1);
    CREATE VIRTUAL TABLE cfts USING fts5(path, body, tokenize='trigram');
    PRAGMA user_version=1;
    """

    /// Builds an index the way Find Anything's scanner fills it; returns ids by relative path.
    private func buildIndex(_ db: MemDB, _ tree: [(String, [(String, Int64, Double, Bool)])]) -> [String: Int] {
        db.run(ArchiveSelfTest.schema)
        var dirId: [String: Int] = [:]
        db.run("INSERT INTO dirs(parent, relpath, mtime, listed) VALUES(NULL,'',1.0,2.0)")
        dirId[""] = db.lastId
        var ids: [String: Int] = [:]
        for (rel, items) in tree {
            guard let did = dirId[rel] else { continue }
            for (name, size, mtime, isDir) in items {
                let ext = isDir ? ARCHIVE_FOLDER_EXT : Arch.extOf(name)
                db.run("INSERT INTO files(dir_id,name,ext,size,mtime,kind) VALUES(\(did),\(q(name)),\(q(ext)),\(size),\(mtime),\(isDir ? 2 : 0))")
                let id = db.lastId
                let full = Arch.joinRel(rel, name)
                db.run("INSERT INTO pfts(rowid, path) VALUES(\(id),\(q(Arch.nfc(full))))")
                ids[full] = id
                if isDir {
                    db.run("INSERT INTO dirs(parent, relpath, mtime, listed) VALUES(\(did),\(q(full)),1.0,2.0)")
                    dirId[full] = db.lastId
                }
            }
        }
        db.run("INSERT INTO meta(key,value) VALUES('last_scan_end','1764300000.5')")
        return ids
    }

    private func thumbsTable(_ db: MemDB, _ name: String) {
        db.run("CREATE TABLE \(name)(id INTEGER PRIMARY KEY, size INTEGER, mtime REAL, status TEXT, src INTEGER, w INTEGER, h INTEGER, data BLOB, at REAL)")
    }

    private func thumb(_ db: MemDB, _ table: String, _ id: Int, _ size: Int64, _ mtime: Double, _ status: String, src: Int = 0, tag: String = "") {
        let blob = tag.isEmpty ? "NULL" : "X'FFD8FFE0' || CAST(\(q(tag)) AS BLOB)"
        db.run("INSERT INTO \(table) VALUES(\(id),\(size),\(mtime),\(q(status)),\(src),160,107,\(blob),1.0)")
    }

    // MARK: Run

    func run(appVersion: String, systemInfo: String) -> String {
        report.add("App version: \(appVersion)")
        report.add("System: \(systemInfo)")
        report.add("SQLite: \(ArchiveDB.version)")
        let scratch = Paths.join(files.cachesDir, "archivetest-\(Ascii.fileStamp())")
        let lib = Paths.join(scratch, "Find Anything")
        let ixDir = Paths.join(lib, "indexes")
        guard files.makeDir(scratch), files.makeDir(lib), files.makeDir(ixDir) else {
            check("T-ARCH-0", "create test folder", false)
            return finish(scratch)
        }
        // Library: drive A (photos, a RAW+JPEG pair, documents, sub-folders, an accented name), drive B (no thumbnails)
        guard let a = MemDB(), let ta = MemDB(), let b = MemDB(), let c = MemDB() else {
            check("T-ARCH-0", "SQLite in memory", false)
            return finish(scratch)
        }
        let ids = buildIndex(a, [
            ("", [("2026 Jobs", 0, 10, true), ("notes.txt", 120, 11, false), ("Cafe\u{0301} Menu.pdf", 5000, 12, false)]),
            ("2026 Jobs", [("Wedding Smith", 0, 20, true), ("DSC_0001.NEF", 50_000_000, 21, false), ("DSC_0001.JPG", 9_000_000, 21.5, false),
                           ("DSC_0002.NEF", 51_000_000, 22, false)]),
            ("2026 Jobs/Wedding Smith", [("IMG_100.CR3", 30_000_000, 30, false), ("contract.docx", 40_000, 31, false)])])
        let nef1 = ids["2026 Jobs/DSC_0001.NEF"] ?? 0, jpg1 = ids["2026 Jobs/DSC_0001.JPG"] ?? 0, nef2 = ids["2026 Jobs/DSC_0002.NEF"] ?? 0
        let cr3 = ids["2026 Jobs/Wedding Smith/IMG_100.CR3"] ?? 0
        a.run("INSERT INTO photo VALUES(\(nef1),50000000,21,1758800000,'NIKON D810','AF-S 24-70mm f/2.8',6000,4000,4,'wedding;bride','ok',NULL)")
        a.run("INSERT INTO photo VALUES(\(nef2),51000000,22,1759500000,'NIKON Z 8','NIKKOR Z 70-200mm',6000,4000,2,'portrait','ok',NULL)")
        a.run("INSERT INTO photo VALUES(\(cr3),30000000,30,1760000000,'Canon EOS R5','RF24-105mm',6000,4000,5,'wedding','ok',NULL)")
        a.run("INSERT INTO cfts(rowid, path, body) VALUES(\(ids["notes.txt"] ?? 0),'notes.txt','remember the ferrari shoot on monday')")
        thumbsTable(ta, "thumbs")
        thumb(ta, "thumbs", jpg1, 9_000_000, 21.5, "ok", tag: "J1")
        thumb(ta, "thumbs", nef1, 50_000_000, 21, "pair", src: jpg1)
        thumb(ta, "thumbs", nef2, 51_000_000, 27, "ok", tag: "OLD")           // made before the file changed
        _ = buildIndex(b, [("", [("Archive 2019", 0, 1, true), ("ferrari.psd", 700_000_000, 2, false)]), ("Archive 2019", [("ab.jpg", 100, 3, false)])])
        let cids = buildIndex(c, [("", [("raw", 0, 1, true)]), ("raw", [("C_0001.NEF", 1000, 5, false), ("c_0002.nef", 1000, 6, false)])])
        c.run("INSERT INTO meta(key,value) VALUES('export_info',\(q("{\"name\":\"Drive C\",\"path\":\"/Volumes/DRIVE_C\",\"kind\":\"external\"}")))")
        thumbsTable(c, "thumbs_export")
        thumb(c, "thumbs_export", cids["raw/C_0001.NEF"] ?? 0, 1000, 5, "ok", tag: "C1")
        let settings = "{\"folders\":[{\"id\":\"aaaa11112222\",\"path\":\"/Volumes/ARCHIVE_A\",\"name\":\"Archive A\",\"kind\":\"external\"},"
            + "{\"id\":\"bbbb33334444\",\"path\":\"/Volumes/Share/Old\",\"name\":\"Old Share\",\"kind\":\"network\"},"
            + "{\"id\":\"cccc55556666\",\"path\":\"/Volumes/GONE\",\"name\":\"No index file\",\"kind\":\"external\"}],\"nightly_hour\":2}"
        let paths = (a: Paths.join(ixDir, "aaaa11112222.sqlite3"), ta: Paths.join(ixDir, "aaaa11112222.thumbs.sqlite3"),
                     b: Paths.join(ixDir, "bbbb33334444.sqlite3"), c: Paths.join(scratch, "Drive C.saindex"), bad: Paths.join(scratch, "bad.saindex"))
        var wrote = files.writeText(settings, to: Paths.join(lib, "settings.json"))
        for (db, p) in [(a, paths.a), (ta, paths.ta), (b, paths.b), (c, paths.c)] {
            wrote = wrote && db.bytes.map { files.writeData($0, to: p) } == true
        }
        wrote = wrote && files.writeText("not an index", to: paths.bad)
        check("T-ARCH-1", "test library and export written in Find Anything's format", wrote)
        let watched = [paths.a, paths.ta, paths.b, paths.c, paths.bad, Paths.join(lib, "settings.json")]
        let before = watched.map { FileManager.default.contents(atPath: $0) }

        let cat = ArchiveCatalog.shared
        let keepConnected = cat.isConnected
        cat.isConnected = { $0 == "/Volumes/ARCHIVE_A" }
        cat.configure(sources: [ArchiveSource(kind: "library", path: lib), ArchiveSource(kind: "file", path: paths.c),
                                ArchiveSource(kind: "file", path: paths.bad)], hidden: [])
        let all = cat.all()
        check("T-ARCH-2", "library + exported file: 3 indexes, an index without its file skipped, a non-index refused",
              all.count == 3 && Set(all.map { $0.name }) == ["Archive A", "Old Share", "Drive C"] && cat.problems.count == 1,
              all.map { $0.name }.joined(separator: ", "))
        guard let ia = all.first(where: { $0.name == "Archive A" }), let ic = all.first(where: { $0.name == "Drive C" }) else {
            cat.isConnected = keepConnected
            return finish(scratch)
        }
        let rootL = cat.listing(ArchiveCatalog.root)
        check("T-ARCH-3", "Archives lists one folder per index", rootL?.entries.count == 3 && rootL?.entries.allSatisfy { $0.kind == .directory } == true)
        let top = cat.listing(cat.virtualPath(ia, ""))?.entries.map { $0.name } ?? []
        check("T-ARCH-4", "browse: folders first, then files (Find Anything's order)",
              top == ["2026 Jobs", "Cafe\u{0301} Menu.pdf", "notes.txt"], top.joined(separator: ", "))
        let jobs = cat.listing(cat.virtualPath(ia, "2026 Jobs"))?.entries ?? []
        let nef = jobs.first { $0.name == "DSC_0001.NEF" }
        check("T-ARCH-5", "sub-folder: names, sizes and dates from the index",
              jobs.map { $0.name } == ["Wedding Smith", "DSC_0001.JPG", "DSC_0001.NEF", "DSC_0002.NEF"] && nef?.size == 50_000_000 && nef?.modified == 21,
              jobs.map { $0.name }.joined(separator: ", "))
        check("T-ARCH-6", "crumbs, readable path and the real place on the drive",
              cat.crumbs(cat.virtualPath(ia, "2026 Jobs/Wedding Smith")).map { $0.name } == ["Archives", "Archive A", "2026 Jobs", "Wedding Smith"]
                && cat.realPath(cat.virtualPath(ia, "2026 Jobs/DSC_0001.NEF")) == "/Volumes/ARCHIVE_A/2026 Jobs/DSC_0001.NEF"
                && cat.isOnline(ia) && !cat.isOnline(all.first { $0.name == "Old Share" }!))
        let jpegHead = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let t1 = nef.flatMap { ArchiveThumbs.data($0.path) }
        let t2 = jobs.first { $0.name == "DSC_0002.NEF" }.flatMap { ArchiveThumbs.data($0.path) }
        check("T-ARCH-7", "thumbnails: a RAW shows its JPEG's stored thumbnail; one made before the file changed is not used",
              t1 == jpegHead + Data("J1".utf8) && t2 == nil)
        let c1 = cat.listing(cat.virtualPath(ic, "raw"))?.entries.first { $0.name == "C_0001.NEF" }
        check("T-ARCH-8", ".saindex: browsed, its thumbnails inside it, the real place from its export info",
              c1.flatMap { ArchiveThumbs.data($0.path) } == jpegHead + Data("C1".utf8)
                && c1.flatMap { cat.realPath($0.path) } == "/Volumes/DRIVE_C/raw/C_0001.NEF")
        func names(_ query: String, _ scope: String = ArchiveCatalog.root) -> Set<String> {
            return Set(cat.search(query, scope: scope, content: true).entries.map { $0.name })
        }
        check("T-ARCH-9", "search: name in every index, document text, short words",
              names("ferrari") == ["ferrari.psd", "notes.txt"] && names("ab") == ["ab.jpg"], "\(names("ferrari"))")
        check("T-ARCH-10", "search: folder words, type:, type:folder",
              names("wedding smith") == ["Wedding Smith", "IMG_100.CR3", "contract.docx"]
                && names("type:nef") == ["DSC_0001.NEF", "DSC_0002.NEF", "C_0001.NEF", "c_0002.nef"]
                && names("type:folder") == ["2026 Jobs", "Wedding Smith", "Archive 2019", "raw"])
        check("T-ARCH-11", "search: camera:, rating:, kw:, date:",
              names("camera:z8") == ["DSC_0002.NEF"] && names("rating:4") == ["DSC_0001.NEF", "IMG_100.CR3"] && names("rating:=5") == ["IMG_100.CR3"]
                && names("kw:wedding") == ["DSC_0001.NEF", "IMG_100.CR3"] && names("date:2025-10") == ["DSC_0002.NEF", "IMG_100.CR3"],
              "\(names("date:2025-10"))")
        check("T-ARCH-12", "search: accents typed either way; one index; one folder",
              names("cafe\u{0301}") == ["Cafe\u{0301} Menu.pdf"] && names("caf\u{00E9}") == ["Cafe\u{0301} Menu.pdf"]
                && names("type:nef", cat.virtualPath(ic, "")) == ["C_0001.NEF", "c_0002.nef"]
                && names("type:cr3,docx", cat.virtualPath(ia, "2026 Jobs/Wedding Smith")) == ["IMG_100.CR3", "contract.docx"])
        cat.configure(sources: cat.sources, hidden: [ia.id])
        check("T-ARCH-13", "a hidden index is neither listed nor searched",
              cat.listing(ArchiveCatalog.root)?.entries.count == 2 && names("ferrari") == ["ferrari.psd"])
        cat.configure(sources: cat.sources, hidden: [])
        // alpha.25 server mode: this PhotoLab shares, and reads its own share back as "another Mac".
        let srv = ArchiveServer.shared
        srv.serverName = "Test Mac"
        srv.serverId = "SELFTEST"
        let keepOwn = cat.ownServerId
        cat.ownServerId = ""
        if srv.start(port: 0) {
            cat.setRemotes([(host: "127.0.0.1", port: srv.port, name: "Test Mac"), (host: "127.0.0.1", port: 1, name: "asleep")])
            let rootR = cat.listing(ArchiveCatalog.root)?.entries ?? []
            let mac = rootR.first { $0.name == "On Test Mac" }
            check("T-ARCH-16", "server mode: a sharing Mac shows up as its own group, one that does not answer is left out",
                  mac != nil && rootR.count == 4, rootR.map { $0.name }.joined(separator: ", "))
            let shared = mac.flatMap { cat.listing($0.path)?.entries } ?? []
            let ra = shared.first { $0.name == "Archive A" }
            let rjobs = ra.flatMap { cat.listing($0.path + "/2026 Jobs")?.entries } ?? []
            let rnef = rjobs.first { $0.name == "DSC_0001.NEF" }
            // Thumbnails come over the network only off the main thread (as the thumbnail views ask).
            let onMain = rnef.flatMap { ArchiveThumbs.data($0.path) }
            var offMain: Data?
            let got = DispatchSemaphore(value: 0)
            DispatchQueue.global().async { offMain = rnef.flatMap { ArchiveThumbs.data($0.path) }; got.signal() }
            _ = got.wait(timeout: .now() + 10)
            check("T-ARCH-17", "server mode: browsing over the network gives the same folders, sizes and thumbnails (never fetched on the main thread)",
                  Set(shared.map { $0.name }) == ["Archive A", "Old Share", "Drive C"]
                    && rjobs.map { $0.name } == jobs.map { $0.name } && rnef?.size == 50_000_000
                    && onMain == nil && offMain == jpegHead + Data("J1".utf8),
                  rjobs.map { $0.name }.joined(separator: ", ") + " main=\(onMain != nil) off=\(offMain != nil)")
            let remoteNef = Set(cat.search("type:nef", scope: mac?.path ?? "", content: true).entries.map { $0.name })
            let both = cat.search("type:nef", scope: ArchiveCatalog.root, content: true).entries
            check("T-ARCH-18", "server mode: the sharing Mac does the search; the top of Archives searches here and there",
                  remoteNef == ["DSC_0001.NEF", "DSC_0002.NEF", "C_0001.NEF", "c_0002.nef"] && both.count == 8, "\(remoteNef) \(both.count)")
            let r0 = cat.remotes.first { $0.port == srv.port }
            // alpha.26: the light "are you there" check is not counted as browsing (the host's dot only
            // blinks for real requests).
            let cl = NSLock()
            var counted = 0
            srv.onRequest = { cl.lock(); counted += 1; cl.unlock() }
            let alive = r0?.ping() == true
            cl.lock(); let afterPing = counted; cl.unlock()
            _ = r0?.list(ArchiveCatalog.key(ia.id), "")
            Thread.sleep(forTimeInterval: 0.2)
            cl.lock(); let afterList = counted; cl.unlock()
            srv.onRequest = nil
            check("T-ARCH-20", "server mode: \"are you there\" answers and is not counted as browsing; a folder request is",
                  alive && afterPing == 0 && afterList == 1, "alive=\(alive) ping=\(afterPing) list=\(afterList)")
            check("T-ARCH-19", "server mode: read-only - unknown requests and indexes are refused",
                  r0?.get("list", [("key", "nope"), ("rel", "")], timeout: 3)?.0 == 404 && r0?.get("delete", timeout: 3)?.0 == 404)
            srv.stop()
            cat.setRemotes([])
        } else {
            check("T-ARCH-16", "server mode: test server started", false)
        }
        cat.ownServerId = keepOwn

        var refused = false
        if let db = try? ArchiveDB(path: paths.a) {
            do { try db.exec("DELETE FROM files") } catch { refused = true }
            db.close()
        }
        check("T-ARCH-14", "the connection refuses changes (read-only open + query_only)", refused)
        for ix in cat.all() { ix.close() }
        let after = watched.map { FileManager.default.contents(atPath: $0) }
        check("T-ARCH-15", "safety: no index, thumbnail store, export or settings file changed (bytes identical)", before == after)
        cat.isConnected = keepConnected
        cat.configure(sources: [ArchiveSource(kind: "library", path: ArchiveCatalog.defaultLibrary)], hidden: [])
        return finish(scratch)
    }

    private func finish(_ scratch: String) -> String {
        if Sys.exists(scratch) {
            let removed = files.removeOwned(scratch)
            check("T-ARCH-90", "test folder removed", removed && !Sys.exists(scratch))
        }
        report.addSummary("RESULT \(failed == 0 ? "ALL PASSED" : "FAILURES PRESENT")")
        report.addSummary("PASSED \(passed) FAILED \(failed)")
        for f in failures { report.addSummary(f) }
        return report.render()
    }
}
