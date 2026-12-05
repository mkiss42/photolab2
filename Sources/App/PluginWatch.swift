// PluginWatch.swift - alpha.113 (plugin protocol 4, InstaBinder release 4): host.watch.
// A plugin names the files it shows (InstaBinder: a binder's pictures); PhotoLab tells it which of them
// changed or went missing ("files.changed" notice). What PhotoLab already hears about is used, nothing is
// polled: FSEvents for the files' folders (changes made on this Mac, on local disks and on shares), PhotoLab's
// own writes (.photoLabFilesWritten, also those the lab network reports), folders PhotoLab changed
// (.findFoldersChanged) and new files (.photoLabNewFiles). A folder that was touched has only its watched files
// looked at (one stat each), off the main thread. Changes made by another Mac outside PhotoLab are not seen
// here; the plugin checks its files itself when asked (InstaBinder: Cmd-R).

import Foundation

final class PluginFileWatch {
    private let queue = DispatchQueue(label: "photolab.pluginwatch", qos: .utility)
    private var files: [String: Set<String>] = [:]           // folder -> watched files in it (queue)
    private var stamps: [String: (Int64, Double)] = [:]       // file -> size, date; size -1 = missing (queue)
    private var stream: FSEventStreamRef?
    private var streamFolders = Set<String>()
    private var pending = Set<String>()
    private var scheduled = false
    private var observers: [NSObjectProtocol] = []
    private let notify: ([String]) -> Void

    /// `notify` is called on a background queue with the files that changed or went missing.
    init(notify: @escaping ([String]) -> Void) {
        self.notify = notify
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .photoLabFilesWritten, object: nil, queue: nil) { [weak self] n in
            self?.touched((n.userInfo?["files"] as? [String] ?? []).map { Paths.parent($0) })
        })
        for name in [Notification.Name.findFoldersChanged, Notification.Name.photoLabNewFiles] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] n in
                self?.touched(n.userInfo?["folders"] as? [String] ?? [])
            })
        }
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
    }

    private static func stamp(_ p: String) -> (Int64, Double) {
        var e: Int32 = 0
        guard let i = Sys.statInfo(p, &e) else { return (-1, 0) }
        return (i.size, i.modified)
    }

    /// The files to watch from now on (replaces the earlier list).
    func set(_ paths: [String]) {
        queue.async {
            var byFolder: [String: Set<String>] = [:]
            for p in paths where p.hasPrefix("/") { byFolder[Paths.parent(p), default: []].insert(p) }
            let all = Set(paths)
            for k in Array(self.stamps.keys) where !all.contains(k) { self.stamps.removeValue(forKey: k) }
            for p in all where self.stamps[p] == nil { self.stamps[p] = PluginFileWatch.stamp(p) }
            self.files = byFolder
            let folders = Set(byFolder.keys)
            if folders != self.streamFolders { self.restart(folders) }
        }
    }

    func touched(_ folders: [String]) {
        if folders.isEmpty { return }
        queue.async {
            for f in folders where self.files[f] != nil { self.pending.insert(f) }
            if self.pending.isEmpty || self.scheduled { return }
            self.scheduled = true
            self.queue.asyncAfter(deadline: .now() + 0.6) { self.check() }
        }
    }

    private func check() {
        scheduled = false
        let folders = pending
        pending.removeAll()
        var changed: [String] = []
        for f in folders {
            for p in files[f] ?? [] {
                let now = PluginFileWatch.stamp(p)
                if let was = stamps[p], was.0 == now.0 && abs(was.1 - now.1) < 0.001 { continue }
                stamps[p] = now
                changed.append(p)
            }
        }
        if !changed.isEmpty { notify(changed.sorted()) }
    }

    private func restart(_ folders: Set<String>) {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        streamFolders = folders
        guard !folders.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info = info else { return }
            let me = Unmanaged<PluginFileWatch>.fromOpaque(info).takeUnretainedValue()
            guard let arr = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            me.touched(Array(Set(arr.prefix(count).map { Paths.parent($0) })) + Array(arr.prefix(count)))
        }
        let createFlags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, cb, &ctx, Array(folders) as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, createFlags) else {
            App.log.warn("W-PLUGIN-2 FSEvents stream not created for \(folders.count) folder(s); a plugin's files update on its own check")
            return
        }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }
}
