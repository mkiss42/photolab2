// EjectWatch.swift  (PhotoLab alpha.174)
// Told by macOS (Disk Arbitration) that a volume is about to be unmounted - ejected in PhotoLab, in Finder or
// by any other app - before it happens. macOS waits for the answer: PhotoLab leaves the volume, closes its
// files there and always agrees. macOS itself still refuses while a file is open (a copy in progress).

import Foundation
import DiskArbitration

final class EjectWatch {
    static let shared = EjectWatch()
    private var session: DASession?
    private let queue = DispatchQueue(label: "photolab.ejectwatch", qos: .userInitiated)
    private var leave: ((String) -> Void)?

    /// `leave(root)` runs on the main thread.
    func start(leave: @escaping (String) -> Void) {
        guard session == nil else { return }
        guard let s = DASessionCreate(kCFAllocatorDefault) else {
            Log.shared?.warn("W-EJECT-2 Disk Arbitration not available; drives ejected in Finder are not let go first")
            return
        }
        self.leave = leave
        session = s
        DARegisterDiskUnmountApprovalCallback(s, nil, { disk, context in
            if let c = context { Unmanaged<EjectWatch>.fromOpaque(c).takeUnretainedValue().asked(disk) }
            return nil      // agreed
        }, Unmanaged.passUnretained(self).toOpaque())
        DASessionSetDispatchQueue(s, queue)
    }

    /// On `queue`. Never waits long: macOS gives an app only some seconds to answer.
    private func asked(_ disk: DADisk) {
        guard let d = DADiskCopyDescription(disk) as? [String: Any],
            let url = d[kDADiskDescriptionVolumePathKey as String] as? URL, Volumes.isEjectable(url.path) else { return }
        let root = url.path
        let left = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { [weak self] in
            self?.leave?(root)
            left.signal()
        }
        _ = left.wait(timeout: .now() + 3)
        let closed = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            FileReads.letGo(under: root)
            closed.signal()
        }
        _ = closed.wait(timeout: .now() + 2)
        Log.shared?.info("Eject: left \(root) before macOS unmounts it")
    }
}
