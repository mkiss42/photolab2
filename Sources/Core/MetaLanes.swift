// MetaLanes.swift - alpha.126 (user): metadata writes in two lanes, so big files don't hold the rest up.
//
// Before, the files to write were cut into groups of 6 in folder order and 3 workers took the next group as
// they finished. A group holding a 1 GB PSD waited for it, and a run of PSDs filled all three workers while a
// thousand RAWs waited. Now (Settings > Photography, on by default) the files are split before anything starts:
// pictures of 100 MB or more that are written themselves (not a sidecar) go one at a time to a lane of their
// own; everything else keeps the groups of 6. One more worker runs for the big lane, and every worker helps the
// other lane when its own has nothing left. No timers, no new threads while it runs. Safety is the same: each
// file is still in one job only, Stop keeps what is done, Undo is unchanged.
// Pure logic (no I/O): FileOperations.writeMetadata uses it; T-PHOTO-111 checks it.

import Foundation

struct MetaLanes {
    /// Pictures this big or bigger go to the big lane (user: 100 MB).
    static let bigBytes: Int64 = 100 << 20
    /// Files per job in the small lane (as before alpha.126).
    static let groupSize = 6

    /// Jobs: indexes into the work list, in order. `big` is empty when the lanes are off.
    let small: [[Int]]
    let big: [[Int]]

    /// `sizes[i]`: the file's size (-1 unknown); `sidecar[i]`: the job writes a sidecar.
    init(sizes: [Int64], sidecar: [Bool], lanes: Bool) {
        var s: [Int] = [], b: [Int] = []
        for i in sizes.indices {
            if lanes && !sidecar[i] && sizes[i] >= MetaLanes.bigBytes { b.append(i) } else { s.append(i) }
        }
        small = stride(from: 0, to: s.count, by: MetaLanes.groupSize).map { Array(s[$0..<min(s.count, $0 + MetaLanes.groupSize)]) }
        big = b.map { [$0] }
    }

    /// Workers to start: the usual ones, plus one for the big lane when it has work.
    func workers(usual: Int) -> Int {
        let jobs = small.count + big.count
        return max(1, min(usual + (big.isEmpty ? 0 : 1), jobs))
    }

    /// Which job a worker takes next. Worker 0 is the big lane's when there is one: big files first, then it
    /// helps with the small ones; the others take small jobs first, then help with the big ones (user).
    /// `nextSmall` / `nextBig`: how many of each were taken so far (the caller holds a lock).
    func next(worker: Int, nextSmall: inout Int, nextBig: inout Int) -> [Int]? {
        let bigFirst = !big.isEmpty && worker == 0
        func takeBig() -> [Int]? { if nextBig < big.count { nextBig += 1; return big[nextBig - 1] }; return nil }
        func takeSmall() -> [Int]? { if nextSmall < small.count { nextSmall += 1; return small[nextSmall - 1] }; return nil }
        return bigFirst ? (takeBig() ?? takeSmall()) : (takeSmall() ?? takeBig())
    }
}
