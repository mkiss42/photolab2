// FaceRules.swift  (PhotoLab P22 / P24, PLAN.md section 8)
// The face tool's rules, as its code has them (ft_compact.py / if_compact.py), checked by --facetest:
// - accept: a name is given only when the distance is under 0.64 AND the detection is good enough
//   (filter_matches: score < 0.67 with distance > 0.4, or score < 0.54, is rejected) AND the face is
//   not bogus (the eyes the detector found lie in the eyes of the 68-point landmarks, or score > 0.8).
// - eyes: eye aspect ratio from the 68 3D landmarks; open > 0.262, squint > 0.24, else closed.
// - pose: pitch / yaw / roll from the 68 3D landmarks against InsightFace's mean shape.

import Foundation

enum FaceRules {
    static let matchDistance: Float = 0.64
    static let eyeOpen: Float = 0.262
    static let eyeSquint: Float = 0.24

    /// filter_matches + check_2d_3d_eyes_match. eyesInside nil = no landmarks (the face tool then
    /// accepts only detections over 0.8).
    static func accept(distance: Float, score: Float, eyesInside: Bool?) -> Bool {
        guard distance < matchDistance else { return false }
        if (score < 0.67 && distance > 0.4) || score < 0.54 { return false }
        return (eyesInside ?? false) || score > 0.8
    }

    enum Eye: String { case open, squint, closed }

    static func eye(_ ear: Float) -> Eye {
        if ear > eyeOpen { return .open }
        if ear > eyeSquint { return .squint }
        return .closed
    }

    private static func dist3(_ a: [Float], _ b: [Float]) -> Float {
        var s: Float = 0
        for i in 0..<min(a.count, b.count) { s += (a[i] - b[i]) * (a[i] - b[i]) }
        return s.squareRoot()
    }

    /// eye_aspect_ratio_3d: 6 points (x, y, z), z included as the face tool does.
    static func ear(_ e: [[Float]]) -> Float {
        guard e.count == 6 else { return 0 }
        let c = dist3(e[0], e[3])
        return c > 0 ? (dist3(e[1], e[5]) + dist3(e[2], e[4])) / (2 * c) : 0
    }

    /// Left (picture left: points 36-41) and right (42-47) eye aspect ratios.
    static func eyes(_ lmk: [[Float]]) -> (left: Float, right: Float)? {
        guard lmk.count == 68 else { return nil }
        return (ear(Array(lmk[36..<42])), ear(Array(lmk[42..<48])))
    }

    /// cv2.pointPolygonTest(contour, pt, measureDist=True): + inside, - outside, distance to the edge.
    static func polygonDistance(_ poly: [(Double, Double)], _ p: (Double, Double)) -> Double {
        guard poly.count >= 2 else { return -1e9 }
        var inside = false, best = Double.greatestFiniteMagnitude
        var j = poly.count - 1
        for i in 0..<poly.count {
            let (xi, yi) = poly[i], (xj, yj) = poly[j]
            if (yi > p.1) != (yj > p.1), p.0 < (xj - xi) * (p.1 - yi) / (yj - yi) + xi { inside.toggle() }
            let dx = xj - xi, dy = yj - yi
            let len = dx * dx + dy * dy
            var t = len > 0 ? ((p.0 - xi) * dx + (p.1 - yi) * dy) / len : 0
            t = max(0, min(1, t))
            let ex = xi + t * dx - p.0, ey = yi + t * dy - p.1
            best = min(best, (ex * ex + ey * ey).squareRoot())
            j = i
        }
        if best == 0 { return 0 }
        return inside ? best : -best
    }

    /// check_2d_3d_eyes_match: false when both detected eye points lie well outside the landmarks' eyes
    /// (by more than a third of the eye's width): a bogus face. nil without landmarks.
    static func eyesInside(lmk: [[Float]], kps: [[Float]]) -> Bool? {
        guard lmk.count == 68, kps.count >= 2 else { return nil }
        func poly(_ r: Range<Int>) -> [(Double, Double)] { return r.map { (Double(lmk[$0][0]).rounded(), Double(lmk[$0][1]).rounded()) } }
        let e1 = poly(36..<42), e2 = poly(42..<48)
        let d1 = max(e1[3].0 - e1[0].0, e1[3].1 - e1[0].1), d2 = max(e2[3].0 - e2[0].0, e2[3].1 - e2[0].1)
        let p1 = (Double(Int(kps[0][0])), Double(Int(kps[0][1]))), p2 = (Double(Int(kps[1][0])), Double(Int(kps[1][1])))
        let t1 = polygonDistance(e1, p1), t2 = polygonDistance(e2, p2)
        let d = Double(Int(max(d1, d2) / 3))
        return !(t1 < -d && t2 < -d)
    }

    /// estimate_affine_matrix_3d23d + P2sRt + matrix2angle: [pitch, yaw, roll] in degrees.
    static func pose(mean: [[Double]], lmk: [[Float]]) -> [Float]? {
        let n = min(mean.count, lmk.count)
        guard n >= 4 else { return nil }
        // Least squares: Xh (n x 4) * P^T (4 x 3) = Y (n x 3), by the normal equations.
        var a = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4)
        var b = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 4)
        for i in 0..<n {
            let x = [mean[i][0], mean[i][1], mean[i][2], 1]
            for r in 0..<4 {
                for c in 0..<4 { a[r][c] += x[r] * x[c] }
                for c in 0..<3 { b[r][c] += x[r] * Double(lmk[i][c]) }
            }
        }
        // Gaussian elimination with partial pivoting.
        for col in 0..<4 {
            var piv = col
            for r in col..<4 where abs(a[r][col]) > abs(a[piv][col]) { piv = r }
            guard abs(a[piv][col]) > 1e-12 else { return nil }
            a.swapAt(col, piv); b.swapAt(col, piv)
            for r in 0..<4 where r != col {
                let f = a[r][col] / a[col][col]
                for c in 0..<4 { a[r][c] -= f * a[col][c] }
                for c in 0..<3 { b[r][c] -= f * b[col][c] }
            }
        }
        // P (3 x 4): row k = column k of the solution.
        var p = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 3)
        for k in 0..<3 { for r in 0..<4 { p[k][r] = b[r][k] / a[r][r] } }
        func norm(_ v: [Double]) -> Double { return (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).squareRoot() }
        let r1 = Array(p[0][0..<3]), r2 = Array(p[1][0..<3])
        let n1 = norm(r1), n2 = norm(r2)
        guard n1 > 0, n2 > 0 else { return nil }
        let u = r1.map { $0 / n1 }, v = r2.map { $0 / n2 }
        let w = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]
        let R = [u, v, w]
        let sy = (R[0][0] * R[0][0] + R[1][0] * R[1][0]).squareRoot()
        var x: Double, y: Double, z: Double
        if sy >= 1e-6 {
            x = atan2(R[2][1], R[2][2]); y = atan2(-R[2][0], sy); z = atan2(R[1][0], R[0][0])
        } else {
            x = atan2(-R[1][2], R[1][1]); y = atan2(-R[2][0], sy); z = 0
        }
        return [x, y, z].map { Float($0 * 180 / Double.pi) }
    }

    /// make_human_readable: the face tool's words for the pose (5 degrees either way is centre).
    static func poseWords(_ p: [Float]) -> String {
        guard p.count == 3 else { return "" }
        let tilt = p[0] < -5 ? "tilt down" : p[0] > 5 ? "tilt up" : "center"
        let pan = p[1] < -5 ? "look left" : p[1] > 5 ? "look right" : "center"
        let roll = p[2] < -5 ? "roll left" : p[2] > 5 ? "roll right" : "straight"
        return "\(tilt) / \(pan) / \(roll)"
    }
}
