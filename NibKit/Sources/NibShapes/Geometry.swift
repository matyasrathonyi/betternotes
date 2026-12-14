import Foundation

/// Internal 2D vector math for the recogniser.
typealias Vec = SIMD2<Double>

extension SIMD2 where Scalar == Double {
    var length: Double { (x * x + y * y).squareRoot() }
    func dot(_ o: Vec) -> Double { x * o.x + y * o.y }
    func cross(_ o: Vec) -> Double { x * o.y - y * o.x }
    func rotated(_ a: Double) -> Vec { Vec(x * cos(a) - y * sin(a), x * sin(a) + y * cos(a)) }
}

func distance(_ a: Vec, _ b: Vec) -> Double { (a - b).length }

func pathLength(_ p: [Vec]) -> Double {
    guard p.count > 1 else { return 0 }
    var l = 0.0
    for i in 1..<p.count { l += distance(p[i - 1], p[i]) }
    return l
}

/// `n` points evenly spaced along the polyline (first and last kept).
func resample(_ p: [Vec], count n: Int) -> [Vec] {
    guard p.count > 1, n > 1 else { return p }
    let total = pathLength(p)
    guard total > 0 else { return [Vec](repeating: p[0], count: n) }
    let step = total / Double(n - 1)
    var out = [p[0]]
    var acc = 0.0
    var prev = p[0]
    var i = 1
    while i < p.count {
        let cur = p[i]
        let d = distance(prev, cur)
        if d > 0, acc + d >= step {
            let t = (step - acc) / d
            let q = prev + (cur - prev) * t
            out.append(q)
            prev = q
            acc = 0
            if out.count == n - 1 { break }
        } else {
            acc += d
            prev = cur
            i += 1
        }
    }
    while out.count < n { out.append(p[p.count - 1]) }
    out[n - 1] = p[p.count - 1]
    return out
}

func centroid(_ p: [Vec]) -> Vec {
    p.reduce(Vec(0, 0), +) / Double(max(p.count, 1))
}

/// Signed area of a closed polygon (shoelace).
func signedArea(_ p: [Vec]) -> Double {
    guard p.count > 2 else { return 0 }
    var a = 0.0
    for i in p.indices { a += p[i].cross(p[(i + 1) % p.count]) }
    return a / 2
}

/// Principal direction of a point cloud: centre and unit direction of the largest spread, and the two variances.
func principalAxis(_ p: [Vec]) -> (center: Vec, direction: Vec, major: Double, minor: Double) {
    let c = centroid(p)
    var sxx = 0.0, syy = 0.0, sxy = 0.0
    for q in p {
        let d = q - c
        sxx += d.x * d.x; syy += d.y * d.y; sxy += d.x * d.y
    }
    let n = Double(max(p.count, 1))
    sxx /= n; syy /= n; sxy /= n
    let angle = 0.5 * atan2(2 * sxy, sxx - syy)
    let tr = sxx + syy, det = sxx * syy - sxy * sxy
    let disc = max(0, tr * tr / 4 - det).squareRoot()
    return (c, Vec(cos(angle), sin(angle)), tr / 2 + disc, max(0, tr / 2 - disc))
}

/// Distance from `p` to the segment `a`-`b`.
func segmentDistance(_ p: Vec, _ a: Vec, _ b: Vec) -> Double {
    let ab = b - a
    let len2 = ab.dot(ab)
    guard len2 > 0 else { return distance(p, a) }
    let t = min(1, max(0, (p - a).dot(ab) / len2))
    return distance(p, a + ab * t)
}

/// Intersection of two infinite lines given by point and direction; nil when nearly parallel.
func intersect(_ p: Vec, _ d: Vec, _ q: Vec, _ e: Vec) -> Vec? {
    let den = d.cross(e)
    guard abs(den) > 1e-6 else { return nil }
    let t = (q - p).cross(e) / den
    return p + d * t
}

/// Solves `a x = b` by Gaussian elimination with partial pivoting; nil when singular.
func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
    var m = a
    var v = b
    let n = v.count
    for col in 0..<n {
        guard let pivot = (col..<n).max(by: { abs(m[$0][col]) < abs(m[$1][col]) }), abs(m[pivot][col]) > 1e-12 else { return nil }
        m.swapAt(col, pivot); v.swapAt(col, pivot)
        for r in (col + 1)..<n {
            let f = m[r][col] / m[col][col]
            if f == 0 { continue }
            for k in col..<n { m[r][k] -= f * m[col][k] }
            v[r] -= f * v[col]
        }
    }
    var x = [Double](repeating: 0, count: n)
    for r in stride(from: n - 1, through: 0, by: -1) {
        var s = v[r]
        for k in (r + 1)..<n { s -= m[r][k] * x[k] }
        x[r] = s / m[r][r]
    }
    return x.allSatisfy(\.isFinite) ? x : nil
}

/// Angle in (-pi, pi].
func wrapAngle(_ a: Double) -> Double {
    var r = a.truncatingRemainder(dividingBy: 2 * .pi)
    if r > .pi { r -= 2 * .pi }
    if r <= -.pi { r += 2 * .pi }
    return r
}
