import Foundation

/// The paper under the graphite pencil.
///
/// A depth field h over one seamless tile of 1024 x 1024 texels (16 texels per page point, so the tile is 64 x 64
/// pt and repeats over the page): 0 is the highest peak of the paper's tooth (graphite sticks there first), 1 the
/// deepest valley. It is generated in code from a fixed seed at first use (no texture asset ships): about 33,000
/// seeded fibres plus a 0.7 pt tooth undulation and fine noise, then rank-equalised so its histogram is uniform
/// on [0, 1] (the share of a pixel's paper above depth L is L at the finest scale).
///
/// Zoom stability: the resolve needs the share C(L) of a pixel's paper that lies above depth L,
/// averaged over the pixel's footprint. A box mip of a linear quantity is exact, so instead of filtering h the
/// paper stores C itself at `knotCount` depth knots L_j for every mip level from level 1 (512 x 512) down, and the
/// resolve interpolates between the two knots around L. Below LOD 1 it reads h at the nearest texel (bilinear h
/// has a narrower local histogram between texels than at texel centres and moved tone by up to 5.5 levels with
/// scroll phase) and blends toward the level-1 knots by the LOD; beyond 8x zoom (LOD below 0) it blends toward
/// bilinear h for smooth grain edges.
///
/// Storage (and the GPU's textures): `height` R8 1024^2; `knots` an R8 2D array of 16 slices, 512^2 with a full mip
/// chain (array mip m = paper level m + 1). 6.3 MB in all.
///
/// The tile no longer repeats exactly. Coverage is the mean of two reads of the same
/// tile, the second at `secondScale` (0.7236, so its period is 88.45 pt) and moved by `secondOffset`, at its own LOD.
/// Both are box-mip exact, so their mean is too; the two periods are incommensurate (the nearest common repeat on
/// a page is off by 3.6 pt, 14 grain lengths). The ramp is 0.35 (was 0.14): light marks get graded tone instead of
/// flat islands.
public final class GraphitePaper: Sendable {
    public static let size = 1024
    public static let texelsPerPoint = 16.0
    public static let knotCount = 16
    /// Penetration over which a texel goes from no graphite to full (height units): T(x) = clamp(x / ramp, 0, 1).
    public static let ramp = 0.35
    /// The second read: scale, offset (page points) and weight.
    public static let secondScale = 0.7236
    public static let secondOffset = (x: 17.31, y: 29.07)
    public static let secondWeight = 0.5
    public static let seed: UInt64 = 0x4E1B6A
    /// Depth of knot j: j x knotStep, j = 0...15 (0 to 1 + ramp).
    public static let knotStep = (1 + ramp) / Double(knotCount - 1)
    /// Mip levels holding knots: 1 (512^2) ... 10 (1^2).
    public static let levelCount = 10

    /// Depth per texel, row-major (y x size + x), value / 255.
    public let height: [UInt8]
    /// `knots[l - 1]` is paper level l: `knotCount` slices of (size >> l)^2 texels, slice-major, value / 255.
    public let knots: [[UInt8]]
    /// Seconds the generation took.
    public let buildSeconds: Double

    /// The one paper every graphite stroke, frame and export samples (built on first use, thread-safe).
    public static let shared = GraphitePaper()

    public init(seed: UInt64 = GraphitePaper.seed) {
        let t0 = Date()
        let h = Self.makeHeight(seed: seed)
        height = h
        knots = Self.makeKnots(h)
        buildSeconds = Date().timeIntervalSince(t0)
    }

    public var memoryBytes: Int { height.count + knots.reduce(0) { $0 + $1.count } }

    /// A content hash of the generated paper (FNV-1a 64 over height then every knot level). Pinned by a test so
    /// a change to the generator (or a platform whose maths differs) is noticed.
    public var contentHash: UInt64 {
        var h: UInt64 = 0xCBF29CE484222325
        func eat(_ a: [UInt8]) { for b in a { h = (h ^ UInt64(b)) &* 0x100000001B3 } }
        eat(height)
        for k in knots { eat(k) }
        return h
    }

    // MARK: coverage (the resolve shader's maths)

    @inline(__always) static func T(_ x: Double) -> Double { min(max(x / ramp, 0), 1) }

    /// Mean graphite share over a pixel's paper footprint at depth `L`, page point (x, y), explicit `lod`
    /// (log2 of texels per pixel: log2(16 / pixels per point)): the mean of the two reads.
    public func coverage(_ L: Double, x: Double, y: Double, lod: Double) -> Double {
        let q = Self.secondScale, w = Self.secondWeight
        let a = single(L, x: x, y: y, lod: lod)
        let b = single(L, x: x * q + Self.secondOffset.x, y: y * q + Self.secondOffset.y, lod: lod + log2(q))
        return a + (b - a) * w
    }

    /// One read of the tile at page point (x, y) (the shader's `coverage1`).
    public func single(_ L: Double, x: Double, y: Double, lod: Double) -> Double {
        let K = Self.knotCount
        let dL = Self.knotStep
        let j = min(max(Int((L / dL).rounded(.down)), 0), K - 2)
        let Lj = Double(j) * dL, Lj1 = Double(j + 1) * dL
        let f = min(max((L - Lj) / dL, 0), 1)
        @inline(__always) func interp(_ h: Double) -> Double {
            let c0 = Self.T(Lj - h)
            return c0 + (Self.T(Lj1 - h) - c0) * f
        }
        var near = 0.0
        if lod < 1 {
            near = interp(nearestHeight(x: x, y: y))
            if lod < 0 {
                let hb = bilinearHeight(x: x, y: y)
                return near + (interp(hb) - near) * min(-lod, 1)
            }
            if lod == 0 { return near }
        }
        let level = min(max(lod, 1), Double(Self.levelCount))
        let l0 = Int(level.rounded(.down))
        let l1 = min(l0 + 1, Self.levelCount)
        let t = level - Double(l0)
        var a = knot(level: l0, slice: j, x: x, y: y)
        var b = knot(level: l0, slice: j + 1, x: x, y: y)
        if t > 0, l1 != l0 {
            a += (knot(level: l1, slice: j, x: x, y: y) - a) * t
            b += (knot(level: l1, slice: j + 1, x: x, y: y) - b) * t
        }
        let kv = a + (b - a) * f
        return lod >= 1 ? kv : near + (kv - near) * lod
    }

    /// h at the texel holding page point (x, y) (wrap).
    public func nearestHeight(x: Double, y: Double) -> Double {
        let n = Self.size
        let i = Self.wrap(Int((x * Self.texelsPerPoint).rounded(.down)), n)
        let j = Self.wrap(Int((y * Self.texelsPerPoint).rounded(.down)), n)
        return Double(height[j * n + i]) / 255
    }

    /// Bilinear h (texel centres at i + 0.5, wrap).
    public func bilinearHeight(x: Double, y: Double) -> Double {
        height.withUnsafeBufferPointer { Self.bilinear($0, n: Self.size, u: x * Self.texelsPerPoint, v: y * Self.texelsPerPoint) }
    }

    /// Knot `slice` of paper level `level` (1...10), bilinear at page point (x, y).
    public func knot(level: Int, slice: Int, x: Double, y: Double) -> Double {
        let n = Self.size >> level
        let s = Self.texelsPerPoint / Double(1 << level)
        return knots[level - 1].withUnsafeBufferPointer {
            Self.bilinear(UnsafeBufferPointer(rebasing: $0[(slice * n * n)..<((slice + 1) * n * n)]), n: n, u: x * s, v: y * s)
        }
    }

    @inline(__always) static func wrap(_ i: Int, _ n: Int) -> Int { let m = i % n; return m < 0 ? m + n : m }

    @inline(__always) static func bilinear(_ img: UnsafeBufferPointer<UInt8>, n: Int, u: Double, v: Double) -> Double {
        let x = u - 0.5, y = v - 0.5
        let fx0 = x.rounded(.down), fy0 = y.rounded(.down)
        let fx = x - fx0, fy = y - fy0
        let x0 = wrap(Int(fx0), n), y0 = wrap(Int(fy0), n)
        let x1 = x0 + 1 == n ? 0 : x0 + 1, y1 = y0 + 1 == n ? 0 : y0 + 1
        let a = Double(img[y0 * n + x0]) * (1 - fx) + Double(img[y0 * n + x1]) * fx
        let b = Double(img[y1 * n + x0]) * (1 - fx) + Double(img[y1 * n + x1]) * fx
        return (a * (1 - fy) + b * fy) / 255
    }

    // MARK: generation

    /// Periodic gradient noise (quintic fade), `cells` lattice cells across the tile; about -0.7...0.7.
    static func gradientNoise(_ out: inout [Double], n: Int, cells: Int, seed: UInt64, salt: UInt64) {
        // Gradients per lattice point (cells x cells, wrapping).
        var gx = [Double](repeating: 0, count: cells * cells), gy = gx
        for cy in 0..<cells {
            for cx in 0..<cells {
                let a = PencilHash.unit(seed, salt, UInt64(cx), UInt64(cy)) * 2 * .pi
                gx[cy * cells + cx] = cos(a)
                gy[cy * cells + cx] = sin(a)
            }
        }
        let k = Double(cells) / Double(n)
        @inline(__always) func fade(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
        gx.withUnsafeBufferPointer { gx in
            gy.withUnsafeBufferPointer { gy in
                out.withUnsafeMutableBufferPointer { o in
                    for j in 0..<n {
                        let Y = (Double(j) + 0.5) * k
                        let iy = Int(Y.rounded(.down)), fy = Y - Double(iy)
                        let y0 = iy % cells, y1 = (iy + 1) % cells
                        let sy = fade(fy)
                        for i in 0..<n {
                            let X = (Double(i) + 0.5) * k
                            let ix = Int(X.rounded(.down)), fx = X - Double(ix)
                            let x0 = ix % cells, x1 = (ix + 1) % cells
                            let n00 = gx[y0 * cells + x0] * fx + gy[y0 * cells + x0] * fy
                            let n10 = gx[y0 * cells + x1] * (fx - 1) + gy[y0 * cells + x1] * fy
                            let n01 = gx[y1 * cells + x0] * fx + gy[y1 * cells + x0] * (fy - 1)
                            let n11 = gx[y1 * cells + x1] * (fx - 1) + gy[y1 * cells + x1] * (fy - 1)
                            let sx = fade(fx)
                            let a = n00 + sx * (n10 - n00)
                            let b = n01 + sx * (n11 - n01)
                            o[j * n + i] += a + sy * (b - a)
                        }
                    }
                }
            }
        }
    }

    /// Short random fibres, Gaussian cross-section, tapered over the last 30 percent of each half, summed with
    /// wrap. Machine direction along x (angle spread +-90 deg / `aniso`). Returns the fibre count.
    static func fibres(_ out: inout [Double], n: Int, tpp: Double, seed: UInt64) -> Int {
        let lenPt = (0.8, 2.6), widthPt = (0.10, 0.22), layers = 2.2, aniso = 1.6
        let tile = Double(n) / tpp
        let meanArea = 0.5 * (lenPt.0 + lenPt.1) * 0.5 * (widthPt.0 + widthPt.1)
        let count = Int(layers * tile * tile / meanArea)
        out.withUnsafeMutableBufferPointer { o in
            for k in 0..<count {
                let i = UInt64(k)
                let cx = PencilHash.unit(seed, 51, i, 0) * Double(n)
                let cy = PencilHash.unit(seed, 51, i, 1) * Double(n)
                let ang = (PencilHash.unit(seed, 51, i, 2) - 0.5) * .pi / aniso
                let ln = (lenPt.0 + (lenPt.1 - lenPt.0) * PencilHash.unit(seed, 51, i, 3)) * tpp
                let wd = (widthPt.0 + (widthPt.1 - widthPt.0) * PencilHash.unit(seed, 51, i, 4)) * tpp
                let ht = 0.5 + 0.5 * PencilHash.unit(seed, 51, i, 5)
                let c = cos(ang), s = sin(ang)
                let half = ln / 2
                let sigma = wd / 2.355
                let inv2s2 = 0.5 / (sigma * sigma)
                let reach = 4 * sigma   // exp(-8): the cross-section is cut at 4 sigma
                let ex = abs(c) * half + abs(s) * reach, ey = abs(s) * half + abs(c) * reach
                let i0 = Int((cx - ex - 0.5).rounded(.down)), i1 = Int((cx + ex - 0.5).rounded(.up))
                let j0 = Int((cy - ey - 0.5).rounded(.down)), j1 = Int((cy + ey - 0.5).rounded(.up))
                let taper0 = half * 0.7, taperInv = 1 / (half * 0.3 + 1e-9)
                for jj in j0...j1 {
                    let dy = Double(jj) + 0.5 - cy
                    let row = wrap(jj, n) * n
                    for ii in i0...i1 {
                        let dx = Double(ii) + 0.5 - cx
                        let u = dx * c + dy * s
                        let au = abs(u)
                        guard au < half else { continue }
                        let v = -dx * s + dy * c
                        guard abs(v) < reach else { continue }
                        let uu = max(au - taper0, 0) * taperInv
                        let prof = exp(-v * v * inv2s2) * min(max(1 - uu, 0), 1)
                        o[row + wrap(ii, n)] += ht * prof
                    }
                }
            }
        }
        return count
    }

    static func standardise(_ a: inout [Double]) {
        let n = Double(a.count)
        let mean = a.reduce(0, +) / n
        var v = 0.0
        for x in a { v += (x - mean) * (x - mean) }
        let sd = (v / n).squareRoot() + 1e-12
        for i in a.indices { a[i] = (a[i] - mean) / sd }
    }

    /// Rank of every value (stable: ties by index), by an LSD radix sort on order-preserving 64-bit keys.
    static func ranks(_ a: [Double]) -> [Int32] {
        let n = a.count
        var keys = [UInt64](repeating: 0, count: n)
        var idx = [Int32](repeating: 0, count: n)
        for i in 0..<n {
            let b = a[i].bitPattern
            keys[i] = b & (1 << 63) != 0 ? ~b : b | (1 << 63)
            idx[i] = Int32(i)
        }
        var k2 = keys, i2 = idx
        var count = [Int](repeating: 0, count: 65537)
        for pass in 0..<4 {
            let shift = UInt64(pass * 16)
            for i in count.indices { count[i] = 0 }
            for k in keys { count[Int((k >> shift) & 0xFFFF) + 1] += 1 }
            for i in 1..<count.count { count[i] += count[i - 1] }
            for i in 0..<n {
                let b = Int((keys[i] >> shift) & 0xFFFF)
                let p = count[b]
                count[b] += 1
                k2[p] = keys[i]
                i2[p] = idx[i]
            }
            swap(&keys, &k2)
            swap(&idx, &i2)
        }
        var r = [Int32](repeating: 0, count: n)
        for (rank, i) in idx.enumerated() { r[Int(i)] = Int32(rank) }
        return r
    }

    /// The depth field, quantised to 8 bits: round(255 x (rank + 0.5) / n).
    static func makeHeight(seed: UInt64) -> [UInt8] {
        let n = size, tpp = texelsPerPoint
        let toothCells = Int((Double(n) / (0.70 * tpp)).rounded())
        let fineCells = Int((Double(n) / (0.25 * tpp)).rounded())
        var tooth = [Double](repeating: 0, count: n * n)
        gradientNoise(&tooth, n: n, cells: toothCells, seed: seed, salt: 21)
        var t2 = [Double](repeating: 0, count: n * n)
        gradientNoise(&t2, n: n, cells: 2 * toothCells, seed: seed, salt: 22)
        for i in tooth.indices { tooth[i] += 0.5 * t2[i] }
        var fine = [Double](repeating: 0, count: n * n)
        gradientNoise(&fine, n: n, cells: fineCells, seed: seed, salt: 41)
        var fib = t2
        for i in fib.indices { fib[i] = 0 }
        _ = fibres(&fib, n: n, tpp: tpp, seed: seed)
        standardise(&tooth); standardise(&fib); standardise(&fine)
        var depth = fine
        for i in depth.indices { depth[i] = -(0.35 * tooth[i] + 0.55 * fib[i] + 0.10 * fine[i]) }   // peaks first
        let r = ranks(depth)
        let total = Double(n * n)
        return r.map { UInt8(((Double($0) + 0.5) / total * 255).rounded()) }
    }

    /// Coverage knots per mip level from level 1: box means of T(L_j - h) (kept in Double between levels,
    /// stored as R8).
    static func makeKnots(_ h: [UInt8]) -> [[UInt8]] {
        let K = knotCount
        var n = size / 2
        // Level 1 from the texels.
        var cur = [Double](repeating: 0, count: K * n * n)
        var table = [[Double]](repeating: [Double](repeating: 0, count: 256), count: K)
        for j in 0..<K { for v in 0..<256 { table[j][v] = T(Double(j) * knotStep - Double(v) / 255) } }
        cur.withUnsafeMutableBufferPointer { c in
            for j in 0..<K {
                let t = table[j]
                for y in 0..<n {
                    for x in 0..<n {
                        let a = Int(h[(2 * y) * size + 2 * x]), b = Int(h[(2 * y) * size + 2 * x + 1])
                        let d = Int(h[(2 * y + 1) * size + 2 * x]), e = Int(h[(2 * y + 1) * size + 2 * x + 1])
                        c[(j * n + y) * n + x] = 0.25 * (t[a] + t[b] + t[d] + t[e])
                    }
                }
            }
        }
        var out: [[UInt8]] = []
        while true {
            out.append(cur.map { UInt8(min(max(($0 * 255).rounded(), 0), 255)) })
            if n == 1 { break }
            let m = n / 2
            var next = [Double](repeating: 0, count: K * m * m)
            for j in 0..<K {
                for y in 0..<m {
                    for x in 0..<m {
                        let base = j * n * n
                        next[(j * m + y) * m + x] = 0.25 * (cur[base + (2 * y) * n + 2 * x] + cur[base + (2 * y) * n + 2 * x + 1]
                            + cur[base + (2 * y + 1) * n + 2 * x] + cur[base + (2 * y + 1) * n + 2 * x + 1])
                    }
                }
            }
            cur = next
            n = m
        }
        return out
    }
}
