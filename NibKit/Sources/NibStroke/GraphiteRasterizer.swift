import CoreGraphics
import Foundation

/// The CPU twin of the graphite pass: per stroke a stamp pass into a deposit
/// (depth by MAX, amount by ADD, both rounded to Float16 after every blend as in the GPU's RGBA16F attachment; the
/// GPU draws `stampGroup` consecutive stamps of a stroke per quad and blends their sum once), then
/// a resolve over the stroke's touched pixels, strokes in order. Sampled at pixel centres, `origin` the page point
/// at the top-left pixel's corner, `scale` pixels per page point. Below `minDepositPixelsPerPoint` the layer is drawn
/// finer and box-averaged.
///
/// The composite: graphite caps only against earlier graphite. Each pixel
/// keeps G, the graphite share laid so far (Float16, as the deposit's .g channel on the GPU). A stroke adds
/// h = max(cap - G, 0) x T and is laid source-over with alpha s = h / (1 - G), so graphite alone reaches exactly
/// G + h (never above the cap), and over pen ink it greys that ink by s, like real graphite over ballpoint. Pen
/// strokes between pencil strokes do not reset G, so screen and export agree whatever lies between.
public enum GraphiteRasterizer {
    /// Consecutive stamps of a stroke the GPU draws as one quad (stroke-relative groups: stamps 0 to 3, 4 to
    /// 7, ...). The quad's fragment adds their amounts at full precision and keeps their deepest depth, and the
    /// attachment blends that once: one Float16 rounding of the amount per group, not per stamp. Region frames draw
    /// whole chunks (`GraphiteChunk.size`, a multiple of this), so they group the same stamps.
    public static let stampGroup = 4

    /// What one call drew (for tests and the perf harness).
    public struct Info: Sendable {
        public var stamps = 0
        public var stampFragments = 0
        public var resolveFragments = 0
        public var supersample = 1
    }

    /// Alpha image (row-major, 0...1) of `strokes` (each its own deposit group), over `base` alpha if given.
    public static func alpha(_ strokes: [[GraphiteStamp]], width: Int, height: Int, origin: CGPoint, scale: Double,
                             model: GraphiteModel = .standard, paper: GraphitePaper = .shared, base: [Double]? = nil) -> [Double] {
        render(strokes, width: width, height: height, origin: origin, scale: scale, model: model, paper: paper, base: base).alpha
    }

    /// `alpha` with what it drew.
    public static func render(_ strokes: [[GraphiteStamp]], width: Int, height: Int, origin: CGPoint, scale: Double,
                              model: GraphiteModel = .standard, paper: GraphitePaper = .shared,
                              base: [Double]? = nil) -> (alpha: [Double], info: Info) {
        var layer = Layer(width: width, height: height, base: base)
        let i = layer.draw(strokes.map { ($0, 1.0) }, origin: origin, scale: scale, model: model, paper: paper)
        return (layer.alpha, i)
    }

    /// Premultiplied colour layer (RGBA as Doubles), the twin of the ink layer: `alpha` and `rgb` what is drawn
    /// (pen ink given as `base`), `graphite` the graphite share G per pixel (see the type's notes).
    public struct Layer {
        public let width: Int
        public let height: Int
        public var alpha: [Double]
        public var rgb: [Double]
        public var graphite: [Double]

        /// `base`: alpha already in the layer; `baseRGB`: its premultiplied colour (default black).
        public init(width: Int, height: Int, base: [Double]? = nil, baseRGB: [Double]? = nil) {
            self.width = width
            self.height = height
            alpha = base ?? [Double](repeating: 0, count: width * height)
            rgb = baseRGB ?? [Double](repeating: 0, count: width * height * 3)
            graphite = [Double](repeating: 0, count: width * height)
        }

        /// Draws strokes (stamps, colour alpha) or (stamps, colour) in order.
        @discardableResult
        public mutating func draw(_ strokes: [([GraphiteStamp], Double)], origin: CGPoint, scale: Double,
                                  model: GraphiteModel = .standard, paper: GraphitePaper = .shared) -> Info {
            draw(strokes.map { ($0.0, InkColor(r: 0, g: 0, b: 0, a: $0.1)) }, origin: origin, scale: scale, model: model, paper: paper)
        }

        /// `stampGroup`: stamps blended as one (the GPU's `GraphiteRasterizer.stampGroup`; 1 rounds after every stamp,
        /// the older behaviour, for tests that tell the two apart). `masks`: per stroke its eraser mask in page space (nil:
        /// none), which scales the stroke's graphite at each pixel by the mask's coverage (`InkMask.coverage`), as the
        /// GPU's resolve does.
        @discardableResult
        public mutating func draw(_ strokes: [([GraphiteStamp], InkColor)], origin: CGPoint, scale: Double,
                                  model: GraphiteModel = .standard, paper: GraphitePaper = .shared,
                                  stampGroup: Int = GraphiteRasterizer.stampGroup, masks: [InkMask?]? = nil) -> Info {
            draw(strokes, groups: nil, origin: origin, scale: scale, model: model, paper: paper, stampGroup: stampGroup, masks: masks)
        }

        /// `groups`: per stroke, each stamp's group (its index in the whole stroke over `stampGroup`), for strokes given
        /// as a subset of their stamps (`GraphiteCanvas` tiles); nil: the stamps are whole strokes.
        mutating func draw(_ strokes: [([GraphiteStamp], InkColor)], groups: [[Int]]?, origin: CGPoint, scale: Double,
                           model: GraphiteModel, paper: GraphitePaper, stampGroup: Int, masks: [InkMask?]? = nil) -> Info {
            let ss = scale < model.minDepositPixelsPerPoint ? Int((model.minDepositPixelsPerPoint / scale).rounded(.up)) : 1
            if ss > 1 {
                var fine = Layer(width: width * ss, height: height * ss)
                for y in 0..<(height * ss) {
                    for x in 0..<(width * ss) {
                        let i = (y / ss) * width + x / ss, j = y * width * ss + x
                        fine.alpha[j] = alpha[i]
                        fine.graphite[j] = graphite[i]
                        for c in 0..<3 { fine.rgb[j * 3 + c] = rgb[i * 3 + c] }
                    }
                }
                var info = fine.draw(strokes, groups: groups, origin: origin, scale: scale * Double(ss), model: model, paper: paper,
                                     stampGroup: stampGroup, masks: masks)
                info.supersample = ss
                let k = 1 / Double(ss * ss)
                for i in alpha.indices { alpha[i] = 0; graphite[i] = 0 }
                for i in rgb.indices { rgb[i] = 0 }
                for y in 0..<(height * ss) {
                    for x in 0..<(width * ss) {
                        let i = (y / ss) * width + x / ss, j = y * width * ss + x
                        alpha[i] += fine.alpha[j] * k
                        graphite[i] += fine.graphite[j] * k
                        for c in 0..<3 { rgb[i * 3 + c] += fine.rgb[j * 3 + c] * k }
                    }
                }
                return info
            }
            var info = Info()
            var dep = Deposit(width: width, height: height)
            for (k, (stamps, color)) in strokes.enumerated() {
                info.stamps += stamps.count
                let g = groups?[k]
                let bb = dep.splat(stamps, group: { g?[$0] ?? $0 / stampGroup }, origin: origin, scale: scale, model: model, info: &info)
                guard bb.x0 < bb.x1, bb.y0 < bb.y1 else { continue }
                info.resolveFragments += (bb.x1 - bb.x0) * (bb.y1 - bb.y0)
                let mask = masks.flatMap { k < $0.count ? $0[k] : nil }
                resolve(&dep, bb, color: color, mask: mask, origin: origin, scale: scale, model: model, paper: paper)
            }
            return info
        }

        private mutating func resolve(_ dep: inout Deposit, _ bb: (x0: Int, y0: Int, x1: Int, y1: Int), color: InkColor,
                                      mask: InkMask?, origin: CGPoint, scale: Double, model m: GraphiteModel, paper: GraphitePaper) {
            let lod = log2(GraphitePaper.texelsPerPoint / scale)
            let ca = min(max(color.a, 0), 1)
            let col = [color.r, color.g, color.b].map { min(max($0, 0), 1) }
            for y in bb.y0..<bb.y1 {
                let py = Double(origin.y) + (Double(y) + 0.5) / scale
                for x in bb.x0..<bb.x1 {
                    let i = y * width + x
                    let L = dep.depth[i], k = dep.amount[i]
                    dep.depth[i] = 0
                    dep.amount[i] = 0
                    guard k > 0 || L > 0 else { continue }
                    let px = Double(origin.x) + (Double(x) + 0.5) / scale
                    // Eraser masks: the stroke's graphite times the mask's coverage (NibGraphite.metal's resolve); a
                    // hidden pixel lays nothing and keeps G, the deposit cleared as everywhere.
                    let mc = mask?.coverage(at: CGPoint(x: px, y: py), pixel: 1 / scale) ?? 1
                    guard mc > 0 else { continue }
                    let t = GraphiteRasterizer.tone(depth: L, amount: k, x: px, y: py, lod: lod, model: m, paper: paper) * ca * mc
                    let cap = GraphiteRasterizer.cap(depth: L, amount: k, model: m)
                    let g = graphite[i]
                    let h = max(cap - g, 0) * t
                    guard h > 0 else { continue }
                    graphite[i] = GraphiteRasterizer.half(g + h)
                    let s = h / (1 - g)
                    alpha[i] = s + (1 - s) * alpha[i]
                    for c in 0..<3 { rgb[i * 3 + c] = s * col[c] + (1 - s) * rgb[i * 3 + c] }
                }
            }
        }
    }

    /// Effective depth: passes fill valleys a little.
    @inline(__always) public static func effectiveDepth(depth L: Double, amount k: Double, model m: GraphiteModel) -> Double {
        L + m.fill * k / (1 + k)
    }

    /// T = C(L_eff) x (1 - e^-k) at a pixel.
    @inline(__always) public static func tone(depth L: Double, amount k: Double, x: Double, y: Double, lod: Double,
                                              model m: GraphiteModel, paper: GraphitePaper) -> Double {
        let le = effectiveDepth(depth: L, amount: k, model: m)
        return paper.coverage(le, x: x, y: y, lod: lod) * -expm1(-k)
    }

    /// The darkness ceiling (with the optional burnish sheen).
    @inline(__always) public static func cap(depth L: Double, amount k: Double, model m: GraphiteModel) -> Double {
        guard m.sheen > 0 else { return m.darkCap }
        return m.darkCap * (1 - m.sheen * min(max(effectiveDepth(depth: L, amount: k, model: m) - 1, 0), 0.5))
    }

    /// Rounds to the nearest Float16 value (round to nearest even), as the GPU's half attachment stores it.
    @inline(__always) public static func half(_ v: Double) -> Double {
        #if arch(arm64)
        return Double(Float16(Float(v)))
        #else
        // Float16 is unavailable on Intel macOS: round the Float32 mantissa to 10 bits (normal range only).
        let f = Float(v)
        guard f != 0, f.isFinite else { return Double(f) }
        let e = f.exponent
        let q = Float(sign: .plus, exponent: e - 10, significand: 1)
        return Double((f / q).rounded(.toNearestOrEven) * q)
        #endif
    }

    // MARK: widening table

    /// Mean coverage of a uniform-histogram paper at depth L: E_h[clamp((L - h) / ramp, 0, 1)], h ~ U(0, 1).
    static func meanCoverage(_ L: Double, ramp: Double) -> Double {
        let q = min(max(L, 0), ramp)
        var out = q * q / (2 * ramp) + max(L - ramp, 0)
        let over = min(max(L - 1, 0), ramp)
        out -= over * over / (2 * ramp)
        return min(out, 1)
    }

    /// I(L0) for L0 = 2.5 i / 255: the area-weighted mean over a disc of meanCoverage(L0 sqrt(1 - r^2)). The
    /// GPU's vertex shader reads the same 256 values (as Float32).
    public static let widenTable: [Float] = {
        let ramp = GraphitePaper.ramp
        return (0..<256).map { i in
            let L0 = 2.5 * Double(i) / 255
            var s = 0.0
            for k in 0..<400 {
                let r = (Double(k) + 0.5) / 400
                s += meanCoverage(L0 * (1 - r * r).squareRoot(), ramp: ramp) * 2 * r
            }
            return Float(s / 400)
        }
    }()

    /// Depth for a footprint widened by area ratio `rho` with the same integrated mean coverage.
    public static func widenedDepth(_ L0: Double, rho: Double) -> Double {
        let t = widenTable
        // I(L0) by linear interpolation on the uniform L0 grid.
        let p = min(max(L0 / 2.5 * 255, 0), 255)
        let i = min(Int(p), 254)
        let target = (Double(t[i]) + (Double(t[i + 1]) - Double(t[i])) * (p - Double(i))) / rho
        // Inverse by search over the monotone table.
        if target <= Double(t[0]) { return 0 }
        var lo = 0, hi = 255
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if Double(t[mid]) < target { lo = mid } else { hi = mid }
        }
        let a = Double(t[lo]), b = Double(t[hi])
        let f = b > a ? (target - a) / (b - a) : 0
        return 2.5 * (Double(lo) + f) / 255
    }

    /// A stamp as the GPU's vertex stage draws it at `scale` pixels per point: widened axes and depth.
    public static func widened(_ s: GraphiteStamp, scale: Double, model m: GraphiteModel) -> (a: Double, b: Double, depth: Double) {
        let px = m.pixelWiden / scale
        let ae = (s.a * s.a + px * px).squareRoot(), be = (s.b * s.b + px * px).squareRoot()
        let rho = ae * be / (s.a * s.b)
        return (ae, be, rho > 1.0001 ? widenedDepth(s.depth, rho: rho) : s.depth)
    }

    // MARK: deposit

    struct Deposit {
        let width: Int
        let height: Int
        var depth: [Double]
        var amount: [Double]
        /// The current stamp group's amount at each pixel it covers (`stampGroup`), and those pixels.
        private var groupAmount: [Double]
        private var inGroup: [Bool]
        private var touched: [Int] = []

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
            depth = [Double](repeating: 0, count: width * height)
            amount = depth
            groupAmount = depth
            inGroup = [Bool](repeating: false, count: width * height)
        }

        /// Stamp pass of one stroke (`group(n)`: stamp n's group; consecutive stamps of a group are blended as one);
        /// returns the touched pixel box (exclusive upper ends).
        mutating func splat(_ stamps: [GraphiteStamp], group: (Int) -> Int, origin: CGPoint, scale: Double, model m: GraphiteModel,
                            info: inout Info) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
            var bb = (x0: width, y0: height, x1: 0, y1: 0)
            let ox = Double(origin.x), oy = Double(origin.y)
            var current = Int.min
            for (n, s) in stamps.enumerated() {
                let g = group(n)
                if g != current { closeGroup(); current = g }
                let (a, b, L0) = GraphiteRasterizer.widened(s, scale: scale, model: m)
                let ca = cos(s.angle), sa = sin(s.angle)
                let hx = ((a * ca) * (a * ca) + (b * sa) * (b * sa)).squareRoot()
                let hy = ((a * sa) * (a * sa) + (b * ca) * (b * ca)).squareRoot()
                let i0 = max(0, Int(((s.x - hx - ox) * scale).rounded(.down)))
                let i1 = min(width, Int(((s.x + hx - ox) * scale).rounded(.up)) + 1)
                let j0 = max(0, Int(((s.y - hy - oy) * scale).rounded(.down)))
                let j1 = min(height, Int(((s.y + hy - oy) * scale).rounded(.up)) + 1)
                guard i0 < i1, j0 < j1 else { continue }
                info.stampFragments += (i1 - i0) * (j1 - j0)
                let ia = 1 / a, ib = 1 / b
                var hit = false
                for y in j0..<j1 {
                    let dy = oy + (Double(y) + 0.5) / scale - s.y
                    for x in i0..<i1 {
                        let dx = ox + (Double(x) + 0.5) / scale - s.x
                        let u = (dx * ca + dy * sa) * ia
                        let v = (-dx * sa + dy * ca) * ib
                        let r2 = u * u + v * v
                        guard r2 < 1 else { continue }
                        hit = true
                        let wt = max(1 - s.skew * u, 0)
                        let one = 1 - r2
                        let i = y * width + x
                        let d = GraphiteRasterizer.half(L0 * one.squareRoot() * wt)
                        if d > depth[i] { depth[i] = d }
                        if !inGroup[i] { inGroup[i] = true; touched.append(i) }
                        groupAmount[i] += s.amount * 2 * one * wt
                    }
                }
                if hit {
                    bb = (min(bb.x0, i0), min(bb.y0, j0), max(bb.x1, i1), max(bb.y1, j1))
                }
            }
            closeGroup()
            return bb
        }

        /// Blends the current group's amounts into the deposit (one Float16 rounding of the sum, then of the blend).
        private mutating func closeGroup() {
            for i in touched {
                amount[i] = GraphiteRasterizer.half(amount[i] + GraphiteRasterizer.half(groupAmount[i]))
                groupAmount[i] = 0
                inGroup[i] = false
            }
            touched.removeAll(keepingCapacity: true)
        }
    }
}

/// Graphite outside the screen: runs of graphite strokes as images on one pixel grid, with the
/// graphite share G carried from run to run, so a pencil stroke after a pen stroke caps against the pencil under
/// it exactly as on screen. Each run is rastered tile by tile (`tileSize` pixels): the working set is one tile's
/// layer plus the run's RGBA8 image, and G is kept per touched tile as Float32 (4 bytes a pixel, only where
/// graphite lies).
public final class GraphiteCanvas {
    public static let tileSize = 256
    /// Page point at the grid's pixel (0, 0) top-left corner, and pixels per page point.
    public let origin: CGPoint
    public let scale: Double
    public let model: GraphiteModel
    public let paper: GraphitePaper
    private var tiles: [SIMD2<Int32>: [Float]] = [:]
    public private(set) var info = GraphiteRasterizer.Info()

    public init(origin: CGPoint, scale: Double, model: GraphiteModel = .standard, paper: GraphitePaper = .shared) {
        self.origin = origin
        self.scale = scale
        self.model = model
        self.paper = paper
    }

    /// Bytes of G kept.
    public var graphiteBytes: Int { tiles.count * Self.tileSize * Self.tileSize * 4 }

    /// One run: premultiplied RGBA8 of `width` x `height` pixels at grid pixel (`x`, `y`), or nil when nothing shows.
    /// `masks`: per stroke its eraser mask in page space, or nil (`Layer.draw`).
    public func draw(_ strokes: [([GraphiteStamp], InkColor)], masks: [InkMask?]? = nil)
        -> (x: Int, y: Int, width: Int, height: Int, rgba: [UInt8])? {
        let kept = strokes.indices.filter { !strokes[$0].0.isEmpty }
        let live = kept.map { strokes[$0] }
        let liveMasks: [InkMask?]? = masks.map { m in kept.map { $0 < m.count ? m[$0] : nil } }
        guard !live.isEmpty else { return nil }
        // Pixels the stamps can touch (widened by up to half a pixel, plus one of margin).
        let m = 2 / scale
        let b = live.reduce(CGRect.null) { $0.union(GraphiteImage.bounds($1.0)) }.insetBy(dx: -m, dy: -m)
        let x0 = Int(((Double(b.minX) - Double(origin.x)) * scale).rounded(.down))
        let y0 = Int(((Double(b.minY) - Double(origin.y)) * scale).rounded(.down))
        let x1 = Int(((Double(b.maxX) - Double(origin.x)) * scale).rounded(.up))
        let y1 = Int(((Double(b.maxY) - Double(origin.y)) * scale).rounded(.up))
        let w = x1 - x0, h = y1 - y0
        guard w > 0, h > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let T = Self.tileSize
        func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }
        // Stamps by tile, in stroke and stamp order.
        let pad = 1.5 / scale
        var buckets: [SIMD2<Int32>: [SIMD2<Int32>]] = [:]
        for (k, st) in live.enumerated() {
            for (n, s) in st.0.enumerated() {
                let r = s.bounds.insetBy(dx: -pad, dy: -pad)
                let i0 = max(floorDiv(Int(((Double(r.minX) - Double(origin.x)) * scale).rounded(.down)), T), floorDiv(x0, T))
                let i1 = min(floorDiv(Int(((Double(r.maxX) - Double(origin.x)) * scale).rounded(.down)), T), floorDiv(x1 - 1, T))
                let j0 = max(floorDiv(Int(((Double(r.minY) - Double(origin.y)) * scale).rounded(.down)), T), floorDiv(y0, T))
                let j1 = min(floorDiv(Int(((Double(r.maxY) - Double(origin.y)) * scale).rounded(.down)), T), floorDiv(y1 - 1, T))
                guard i0 <= i1, j0 <= j1 else { continue }
                for ty in j0...j1 { for tx in i0...i1 { buckets[SIMD2(Int32(tx), Int32(ty)), default: []].append(SIMD2(Int32(k), Int32(n))) } }
            }
        }
        for ty in floorDiv(y0, T)...floorDiv(y1 - 1, T) {
            for tx in floorDiv(x0, T)...floorDiv(x1 - 1, T) {
                // This tile's part of the run's rect.
                let sx0 = max(tx * T, x0), sy0 = max(ty * T, y0), sx1 = min((tx + 1) * T, x1), sy1 = min((ty + 1) * T, y1)
                let key = SIMD2(Int32(tx), Int32(ty))
                guard sx0 < sx1, sy0 < sy1, let bucket = buckets[key] else { continue }
                let o = CGPoint(x: Double(origin.x) + Double(sx0) / scale, y: Double(origin.y) + Double(sy0) / scale)
                // Each stamp keeps its group in the whole stroke (a tile holds a subset of the stroke's stamps).
                var parts: [([GraphiteStamp], InkColor)] = [], groups: [[Int]] = [], partMasks: [InkMask?] = []
                var last = -1
                for e in bucket {
                    let k = Int(e.x)
                    if k != last { parts.append(([], live[k].1)); groups.append([]); partMasks.append(liveMasks?[k] ?? nil); last = k }
                    parts[parts.count - 1].0.append(live[k].0[Int(e.y)])
                    groups[groups.count - 1].append(Int(e.y) / GraphiteRasterizer.stampGroup)
                }
                let sw = sx1 - sx0, sh = sy1 - sy0
                var layer = GraphiteRasterizer.Layer(width: sw, height: sh)
                var g = tiles[key]
                if let g {
                    for y in 0..<sh { for x in 0..<sw { layer.graphite[y * sw + x] = Double(g[(sy0 - ty * T + y) * T + sx0 - tx * T + x]) } }
                }
                let i = layer.draw(parts, groups: groups, origin: o, scale: scale, model: model, paper: paper,
                                   stampGroup: GraphiteRasterizer.stampGroup, masks: liveMasks == nil ? nil : partMasks)
                info.stamps += i.stamps
                info.stampFragments += i.stampFragments
                info.resolveFragments += i.resolveFragments
                info.supersample = i.supersample
                if g == nil { g = [Float](repeating: 0, count: T * T) }
                for y in 0..<sh {
                    for x in 0..<sw {
                        let j = y * sw + x
                        g![(sy0 - ty * T + y) * T + sx0 - tx * T + x] = Float(layer.graphite[j])
                        guard layer.alpha[j] > 0 else { continue }
                        let k = ((sy0 - y0 + y) * w + sx0 - x0 + x) * 4
                        for c in 0..<3 { out[k + c] = UInt8(min(max(layer.rgb[j * 3 + c] * 255, 0), 255).rounded()) }
                        out[k + 3] = UInt8(min(max(layer.alpha[j] * 255, 0), 255).rounded())
                    }
                }
                tiles[key] = g
            }
        }
        return (x0, y0, w, h, out)
    }
}

/// A run of graphite strokes as one image (tests and callers without a page grid).
public enum GraphiteImage {
    /// Export resolution, pixels per page point (300 dpi).
    public static let exportScale = 300.0 / 72

    /// Premultiplied RGBA8 of the strokes, `width` x `height` pixels, `origin` at the top-left pixel's corner.
    public static func rgba(_ strokes: [([GraphiteStamp], InkColor)], width: Int, height: Int, origin: CGPoint,
                            scale: Double, model: GraphiteModel = .standard, paper: GraphitePaper = .shared,
                            masks: [InkMask?]? = nil) -> [UInt8] {
        var layer = GraphiteRasterizer.Layer(width: width, height: height)
        layer.draw(strokes, origin: origin, scale: scale, model: model, paper: paper, masks: masks)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) where layer.alpha[i] > 0 {
            for c in 0..<3 { out[i * 4 + c] = UInt8(min(max(layer.rgb[i * 3 + c] * 255, 0), 255).rounded()) }
            out[i * 4 + 3] = UInt8(min(max(layer.alpha[i] * 255, 0), 255).rounded())
        }
        return out
    }

    public static func bounds(_ stamps: [GraphiteStamp]) -> CGRect {
        stamps.reduce(CGRect.null) { $0.union($1.bounds) }
    }
}
