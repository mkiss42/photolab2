// ArchiveService.swift
// 1.0.0-alpha.150 (user, Decision Log 2026-12-10 "Restores"): the lab's archive service - the in-house service that
// restores Elvis assets from LTO tape and keeps Elvis's archive fields in step (the Elvis Browser's LTO tool). Not
// Elvis: PhotoLab asks it for a restore (only when the user clicked for one - every restore is deliberate) and reads
// its restore list. Two requests only:
//   GET <service>/api/archive/restore?elvisId=<ids>&userId=<Elvis user>&withCredentials=false
//   GET <service>/api/archive/restoreList
// Its address is set in Settings > Elvis (never in the repo); "LTO interaction" there turns it off. The Elvis
// Browser crashed when the service was not there: here every request has a short timeout and an answer in words.
// Restore-list status (user): 0 waiting, 1 done, anything else "the tape is not in the machine - the archive person
// has been told" (still waiting, from the user's side). An asset counts as back only when its status is 1 AND
// Elvis no longer says it is archived (this round; the user tests whether the flag lags).

import Foundation

struct ArchiveError: Error {
    let message: String
    init(_ m: String) { message = m }
}

struct RestoreEntry {
    let elvisID: String
    let user: String
    let status: Int?
    let modified: Double
    /// alpha.151: the tape job it is part of (the tape queue's requestId) and its tape - who waits on which tape job.
    var jobRef: String = ""
    var mediaLocation: String = ""

    /// The Elvis Browser's words for a status: 0 (or none) Submitted, 1 Retrieved, 2 Missing Media, 3 No Media.
    static func label(_ status: Int?) -> String {
        switch status ?? 0 {
        case 0: return "Submitted"
        case 1: return "Retrieved"
        case 2: return "Missing Media"
        case 3: return "No Media"
        default: return "Status \(status ?? 0)"
        }
    }
}

final class ArchiveService {
    let base: String
    /// (request) -> (HTTP status, body, error in words) - replaced by the self-test.
    typealias Send = (URLRequest) -> (status: Int, data: Data, error: String?)
    private let send: Send

    /// nil for an address that is not http(s)://host[:port].
    init?(base given: String, send: Send? = nil) {
        var b = given.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        guard let u = URL(string: b), let s = u.scheme?.lowercased(), s == "http" || s == "https", let h = u.host, !h.isEmpty,
              u.query == nil else { return nil }
        base = b
        self.send = send ?? ArchiveService.urlSend
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8                 // the service is on the lab network: 8 s is "not there"
        c.timeoutIntervalForResource = 20
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    private static func urlSend(_ r: URLRequest) -> (status: Int, data: Data, error: String?) {
        let sem = DispatchSemaphore(value: 0)
        var out: (status: Int, data: Data, error: String?) = (0, Data(), "no answer")
        session.dataTask(with: r) { d, resp, e in
            out = ((resp as? HTTPURLResponse)?.statusCode ?? 0, d ?? Data(), e?.localizedDescription)
            sem.signal()
        }.resume()
        if sem.wait(timeout: .now() + 25) == .timedOut { return (0, Data(), "no answer in 25 seconds") }
        return out
    }

    /// The address of a restore request (ids: Elvis's own characters only, else nil).
    static func restoreURL(base: String, ids: [String], user: String) -> URL? {
        guard !ids.isEmpty, ids.allSatisfy({ ElvisClient.isAssetID($0) }), !user.isEmpty else { return nil }
        var c = URLComponents(string: base + "/api/archive/restore")
        c?.queryItems = [URLQueryItem(name: "elvisId", value: ids.joined(separator: ",")),
                         URLQueryItem(name: "userId", value: user),
                         URLQueryItem(name: "withCredentials", value: "false")]
        return c?.url
    }

    private func get(_ url: URL) throws -> Data {
        var r = URLRequest(url: url)
        r.httpMethod = "GET"
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let a = send(r)
        if let e = a.error { throw ArchiveError("Can't reach the archive service (\(e)).") }
        guard (200..<300).contains(a.status) else { throw ArchiveError("The archive service answered HTTP \(a.status).") }
        return a.data
    }

    /// Ask for these assets to be restored from tape (50 to a request). Only on the user's click.
    func restore(ids: [String], user: String) throws -> String {
        let unique = Array(Set(ids)).sorted()
        var answers: [String] = []
        var i = 0
        while i < unique.count {
            let chunk = Array(unique[i..<min(unique.count, i + 50)])
            i += 50
            guard let url = ArchiveService.restoreURL(base: base, ids: chunk, user: user) else {
                throw ArchiveError("Refused: not Elvis asset ids (nothing was requested).")
            }
            let d = try get(url)
            answers.append(String(decoding: d.prefix(300), as: UTF8.self))
        }
        return answers.joined(separator: " / ")
    }

    func restoreList() throws -> [RestoreEntry] {
        guard let url = URL(string: base + "/api/archive/restoreList") else { throw ArchiveError("Bad archive service address.") }
        return try ArchiveService.parseList(try get(url))
    }

    /// The restore list, newest first; entries without an Elvis id (the service pads its list with empty ones) left out.
    static func parseList(_ d: Data) throws -> [RestoreEntry] {
        guard let a = (try? JSONSerialization.jsonObject(with: d)) as? [Any] else { throw ArchiveError("The archive service sent something that is not its list.") }
        var out: [RestoreEntry] = []
        for x in a {
            guard let e = x as? [String: Any] else { continue }
            let id = ElvisClient.str(e["elvisID"])
            if id.isEmpty { continue }
            out.append(RestoreEntry(elvisID: id, user: ElvisClient.str(e["user"]), status: ElvisClient.int(e["status"]),
                                    modified: ElvisClient.double(e["modified"]) ?? 0, jobRef: ElvisClient.str(e["jobRef"]),
                                    mediaLocation: ElvisClient.str(e["mediaLocation"])))
        }
        return out.sorted { $0.modified > $1.modified }
    }

    /// Each asset's newest status in the list (nil: not in it).
    static func latestStatus(_ list: [RestoreEntry]) -> [String: Int?] {
        var out: [String: Int?] = [:]
        for e in list.sorted(by: { $0.modified > $1.modified }) where out[e.elvisID] == nil { out[e.elvisID] = .some(e.status) }
        return out
    }
}

// MARK: - Restore and download (the jobs a download of archived assets can leave behind)

struct RestoreDownload: Codable {
    enum State: String, Codable {
        case waiting            // restore asked for, not back yet
        case tapeNotIn          // the archive person has been told to put the tape in
        case downloaded
        case destinationMissing // back, but the folder can't be reached
        case backOnTape         // was back, went to tape again before it could be downloaded
        case failed             // the download failed (the note says why)
    }
    struct Asset: Codable {
        var id: String
        var name: String
        var path: String        // PhotoLab's Elvis path
        var size: Int64
        var state: State
        var note: String
        var seenBack: Bool
    }
    var id: String
    var created: Double
    var dest: String
    var assets: [Asset]

    var active: Bool { return assets.contains { $0.state != .downloaded } }

    func count(_ s: State) -> Int { return assets.filter { $0.state == s }.count }
}

enum RestoreRules {
    /// Back from tape: the restore is done AND Elvis no longer says archived (user, this round: both).
    static func isBack(status: Int??, archived: Bool) -> Bool {
        if case .some(.some(1)) = status { return !archived }
        return false
    }

    /// An asset's next state from fresh facts; `download` true when it should be downloaded now.
    static func next(_ a: RestoreDownload.Asset, status: Int??, archived: Bool, destReachable: Bool) -> (state: RestoreDownload.State, seenBack: Bool, download: Bool) {
        if a.state == .downloaded { return (.downloaded, a.seenBack, false) }
        if a.state == .failed { return (.failed, a.seenBack, false) }
        if isBack(status: status, archived: archived) {
            return destReachable ? (.waiting, true, true) : (.destinationMissing, true, false)
        }
        if archived && a.seenBack { return (.backOnTape, true, false) }
        if a.state == .backOnTape { return (.backOnTape, a.seenBack, false) }
        if case .some(.some(let s)) = status, s != 0, s != 1 { return (.tapeNotIn, a.seenBack, false) }
        return (.waiting, a.seenBack, false)
    }
}

// MARK: - The tape library's queue (alpha.151, user)
// What the tape library is doing now (StorNext's fsqueue report: the jobs copying, queued or waiting for a tape),
// shown in the LTO tool, asked every 10 seconds while the tool shows (user: not more, it is a busy machine).
// The server is on the lab's internal network with its own certificate: PhotoLab does not check that certificate
// (user) - for this one address only, and only while LTO interaction is on. The answer's layout differs between
// StorNext versions, so it is read loosely: every entry with a request id, anywhere in it, its fields in either
// spelling (requestState / state, mediaId / mediaid ...).

struct TapeJob {
    let requestID: String
    let state: String
    let position: String
    let media: String
    let totalFiles: Int?
    let filesCopied: Int?
    let filesFailed: Int?
    let totalData: Double?
    let dataCopied: Double?
    let runTime: String
    let user: String
    let startTime: Double?
    let requestType: String

    /// The users waiting on this tape job: the restore requests whose jobRef is its request id (or, without one,
    /// whose tape is its tape) - as the Elvis Browser matched them.
    func users(_ restores: [RestoreEntry]) -> [String] {
        let mine = restores.filter { r in
            !r.jobRef.isEmpty ? r.jobRef == requestID : (!media.isEmpty && r.mediaLocation == media)
        }
        var out: [String] = []
        for r in mine where !r.user.isEmpty && !out.contains(r.user) { out.append(r.user) }
        if out.isEmpty && !user.isEmpty { out = [user] }
        return out
    }
}

enum TapeQueue {
    /// The jobs in a fsqueue answer (JSON), in the order found; one per request id (later entries fill in fields).
    static func parse(_ d: Data) throws -> [TapeJob] {
        guard let top = try? JSONSerialization.jsonObject(with: d) else { throw ArchiveError("The tape library sent something that is not its queue.") }
        var order: [String] = []
        var merged: [String: [String: Any]] = [:]
        func walk(_ x: Any, depth: Int) {
            guard depth < 12 else { return }
            if let a = x as? [Any] { for e in a { walk(e, depth: depth + 1) }; return }
            guard let o = x as? [String: Any] else { return }
            var low: [String: Any] = [:]
            for (k, v) in o { low[k.lowercased()] = v }
            let id = ElvisClient.str(low["requestid"])
            if !id.isEmpty {
                if merged[id] == nil { order.append(id); merged[id] = [:] }
                for (k, v) in low where !(v is [Any]) && !(v is [String: Any]) { merged[id]?[k] = v }
            }
            for (_, v) in o where v is [Any] || v is [String: Any] { walk(v, depth: depth + 1) }
        }
        walk(top, depth: 0)
        return order.compactMap { id in
            guard let m = merged[id] else { return nil }
            func s(_ keys: String...) -> String {
                for k in keys { let v = ElvisClient.str(m[k]); if !v.isEmpty { return v } }
                return ""
            }
            func i(_ keys: String...) -> Int? {
                for k in keys { if let v = ElvisClient.int(m[k]) { return v }; if let t = Int(ElvisClient.str(m[k])) { return t } }
                return nil
            }
            func dbl(_ keys: String...) -> Double? {
                for k in keys { if let v = ElvisClient.double(m[k]) { return v }; if let t = Double(ElvisClient.str(m[k])) { return t } }
                return nil
            }
            return TapeJob(requestID: id, state: s("requeststate", "state").uppercased(), position: s("queuepos", "positioninqueue"),
                           media: s("mediaid", "mediaid2"), totalFiles: i("totalfiles"), filesCopied: i("filescopied"), filesFailed: i("filesfailed"),
                           totalData: dbl("totaldatasize"), dataCopied: dbl("datacopied"), runTime: s("runtime"), user: s("user"),
                           startTime: dbl("starttime"), requestType: s("requesttype"))
        }
    }

    /// The report's address under the tape library's address (https://server).
    static func url(_ base: String) -> URL? {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        guard let u = URL(string: b), let s = u.scheme?.lowercased(), s == "https" || s == "http", let h = u.host, !h.isEmpty, u.query == nil else { return nil }
        return URL(string: b + "/sws/v2/report/fsqueue/status?format=json")
    }

    /// Accepts the certificate of exactly one host (the tape library's), for this session only.
    private final class TrustOne: NSObject, URLSessionDelegate {
        let host: String
        init(_ h: String) { host = h.lowercased() }
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               challenge.protectionSpace.host.lowercased() == host, let t = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: t))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    /// The queue now (call off the main thread; 8 seconds at most).
    static func fetch(_ base: String) throws -> [TapeJob] {
        guard let url = url(base), let host = url.host else { throw ArchiveError("The tape library's address is not an https address (Settings > Elvis).") }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 15
        c.urlCache = nil
        let session = URLSession(configuration: c, delegate: TrustOne(host), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var r = URLRequest(url: url)
        r.httpMethod = "GET"
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let sem = DispatchSemaphore(value: 0)
        var out: (Int, Data, String?) = (0, Data(), "no answer")
        session.dataTask(with: r) { d, resp, e in
            out = ((resp as? HTTPURLResponse)?.statusCode ?? 0, d ?? Data(), e?.localizedDescription)
            sem.signal()
        }.resume()
        if sem.wait(timeout: .now() + 20) == .timedOut { throw ArchiveError("Can't reach the tape library (no answer).") }
        if let e = out.2 { throw ArchiveError("Can't reach the tape library (\(e)).") }
        guard (200..<300).contains(out.0) else { throw ArchiveError("The tape library answered HTTP \(out.0).") }
        return try parse(out.1)
    }
}
