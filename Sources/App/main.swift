// main.swift
// Find: a fast, careful file browser for macOS 10.13 and later.
//
// Command-line options (used by build.sh to test the finished app on this Mac):
//   --version     print the version and exit
//   --selfcheck   run the Safety Self-Check without opening windows, print the report, exit (0 = all passed)
//   --searchtest  run the Search Self-Test the same way
//   --indextest   run the Index Self-Test the same way
//   --phototest   run the Photo Metadata Self-Test (exit 0 passed, 1 warnings, 2 a file changed)
//   --archivetest run the Archives Self-Test (Find Anything indexes, read-only; exit 0 passed)
//   --elvistest   run the Elvis Self-Test (a stand-in Elvis in memory: nothing is sent; exit 0 passed)
//   --plugintest <bundle>  PhotoLab and a built plugin agree (alpha.53)

import AppKit

let arguments = CommandLine.arguments
if arguments.contains("--version") {
    print("PhotoLab \(App.version)")
    exit(0)
}
if arguments.contains("--selfcheck") {
    App.start()
    let check = SafetySelfCheck(ops: App.ops, files: App.files)
    let text = check.run(appVersion: App.version, systemInfo: App.systemInfo)
    let path = Paths.join(App.files.logsDir, "selfcheck-\(Ascii.fileStamp()).txt")
    App.files.writeText(text, to: path)
    App.log.info("Command-line self-check: passed \(check.passed), failed \(check.failed)")
    App.log.flush()
    print(text, terminator: "")
    exit(check.failed == 0 ? 0 : 1)
}

if arguments.contains("--searchtest") {
    App.start()
    let t = SearchSelfTest(files: App.files, isPackage: { p, ext in KindCache.shared.isPackage(path: p, ext: ext) })
    let text = t.run(appVersion: App.version, systemInfo: App.systemInfo)
    App.files.writeText(text, to: Paths.join(App.files.logsDir, "searchtest-\(Ascii.fileStamp()).txt"))
    App.log.info("Command-line search self-test: passed \(t.passed), failed \(t.failed)")
    App.log.flush()
    print(text, terminator: "")
    exit(t.failed == 0 ? 0 : 1)
}

if let i = arguments.index(of: "--facetest") {
    App.start()
    let m = i + 2 < arguments.count ? arguments[i + 1] : nil
    let pic = i + 2 < arguments.count ? arguments[i + 2] : nil
    let t = FaceSelfTest(files: App.files)
    let text = t.run(models: m, picture: pic, appVersion: App.version)
    App.files.writeText(text, to: Paths.join(App.files.logsDir, "facetest-\(Ascii.fileStamp()).txt"))
    App.log.flush()
    print(text, terminator: "")
    exit(t.failed == 0 ? 0 : 1)
}

// PhotoLab P24/P25: CLIP's 512 numbers for one picture (the clip workflow compares them with Hugging Face's).
if let i = arguments.index(of: "--clipembed"), i + 2 < arguments.count {
    App.start()
    let t0 = Date()
    guard let im = FacePixels.picture(file: arguments[i + 2], maxSide: 0), let v = ClipEngine.shared.embed(im, model: arguments[i + 1]) else {
        print("ERROR " + ClipEngine.shared.lastError)
        exit(1)
    }
    let d = try? JSONSerialization.data(withJSONObject: ["vector": v.map { Double($0) }, "seconds": Date().timeIntervalSince(t0)])
    print(d.flatMap { String(data: $0, encoding: .utf8) } ?? "ERROR")
    exit(0)
}

// PhotoLab P25: CLIP's token ids and 512 numbers for phrases (the clip workflow compares them with Hugging Face's).
// --cliptext MODEL MERGES "phrase" ["phrase" ...]
if let i = arguments.index(of: "--cliptext"), i + 3 < arguments.count {
    App.start()
    var out: [[String: Any]] = []
    for t in arguments[(i + 3)...] {
        guard let r = ClipEngine.shared.embedText(t, model: arguments[i + 1], merges: arguments[i + 2]) else {
            print("ERROR " + ClipEngine.shared.lastError)
            exit(1)
        }
        out.append(["text": t, "ids": r.ids, "vector": r.vector.map { Double($0) }])
    }
    let d = try? JSONSerialization.data(withJSONObject: ["phrases": out])
    print(d.flatMap { String(data: $0, encoding: .utf8) } ?? "ERROR")
    exit(0)
}

// PhotoLab P22: the face engine's numbers for one picture as JSON (CI compares them with the face tool's code).
if let i = arguments.index(of: "--faceattrs"), i + 2 < arguments.count {
    App.start()
    let out = FaceSelfTest.attributesJSON(models: arguments[i + 1], picture: arguments[i + 2])
    print(out)
    exit(out.hasPrefix("{") ? 0 : 1)
}

if let i = arguments.index(of: "--ftptest") {
    App.start()
    let addr = i + 1 < arguments.count ? arguments[i + 1] : "127.0.0.1:2121"
    let t = FTPSelfTest(files: App.files)
    let text = t.run(server: addr, appVersion: App.version)
    App.files.writeText(text, to: Paths.join(App.files.logsDir, "ftptest-\(Ascii.fileStamp()).txt"))
    App.log.flush()
    print(text, terminator: "")
    exit(t.failed == 0 ? 0 : 1)
}

if arguments.contains("--indextest") {
    App.start()
    let t = IndexSelfTest(files: App.files, isPackage: { p, ext in KindCache.shared.isPackage(path: p, ext: ext) })
    let text = t.run(appVersion: App.version, systemInfo: App.systemInfo)
    App.files.writeText(text, to: Paths.join(App.files.logsDir, "indextest-\(Ascii.fileStamp()).txt"))
    App.log.info("Command-line index self-test: passed \(t.passed), failed \(t.failed)")
    App.log.flush()
    print(text, terminator: "")
    exit(t.failed == 0 ? 0 : 1)
}

if let i = arguments.firstIndex(of: "--plugintest"), i + 1 < arguments.count {
    // alpha.53 (P23): PhotoLab and a built plugin agree (manifest, start, describe, shutdown).
    App.start()
    let r = PluginSelfTest.run(bundle: arguments[i + 1])
    App.log.info("Command-line plugin self-test: failed \(r.failed)")
    App.log.flush()
    print(r.text, terminator: "")
    exit(r.failed == 0 ? 0 : 1)
}

if arguments.contains("--elvistest") {
    // 1.0.0-alpha.134: the Elvis client (read-only, only thumbnails and previews, login handling).
    App.start()
    let t = ElvisSelfTest()
    let text = t.run(appVersion: App.version, systemInfo: App.systemInfo)
    App.files.writeText(text, to: Paths.join(App.files.logsDir, "elvistest-\(Ascii.fileStamp()).txt"))
    App.log.info("Command-line Elvis self-test: passed \(t.passed), failed \(t.failed)")
    App.log.flush()
    print(text, terminator: "")
    exit(t.failed == 0 ? 0 : 1)
}

if arguments.contains("--archivetest") {
    // 1.0.0-alpha.22: Archives (Find Anything indexes, read-only).
    App.start()
    let t = ArchiveSelfTest(files: App.files)
    let text = t.run(appVersion: App.version, systemInfo: App.systemInfo)
    App.files.writeText(text, to: Paths.join(App.files.logsDir, "archivetest-\(Ascii.fileStamp()).txt"))
    App.log.info("Command-line archives self-test: passed \(t.passed), failed \(t.failed)")
    App.log.flush()
    print(text, terminator: "")
    exit(t.failed == 0 ? 0 : 1)
}

if arguments.contains("--phototest") {
    App.start()
    let t = PhotoSelfTest(files: App.files)
    let text = t.run(appVersion: App.version, systemInfo: App.systemInfo)
    App.files.writeText(text, to: Paths.join(App.files.logsDir, "phototest-\(Ascii.fileStamp()).txt"))
    App.log.info("Command-line photo metadata self-test: passed \(t.passed), failed \(t.failed), skipped \(t.skipped)")
    App.log.flush()
    print(text, terminator: "")
    exit(t.exitCode)
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.regular)
application.run()
