import CoreGraphics
import Foundation
import Testing
import NibStroke

// NibInk.metal ported line by line to Float (the vertex stage's box per piece, the signed distance for the
// round and the elliptical nib, coverage and the owner rule) against the CPU twin (SDFRasterizer, Double), pixel by
// pixel over white. Keep this port in step with the shader. It found the centre-line normal instability at Tip
// Flatness 100% (fixed: the normal comes from the tangent inside a piece) and, with the box modelled, the halo the
// first-order distance puts past a flat nib's tips, which the GPU clips at the box (the twin clips there too now).

private func f2(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x, y) }
private func dot(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { (a * b).sum() }

private func dist2(_ d: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t: Float) -> Float {
    let v = d + t * (2 * a + t * b); return dot(v, v)
}
private func polish(_ d: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t0: Float) -> Float {
    var t = t0
    for _ in 0..<2 {
        let v = d + t * (2 * a + t * b), tg = a + t * b
        let g = dot(v, tg), gp = 2 * dot(tg, tg) + dot(v, b)
        if gp > 1e-20 { t = min(max(t - g / gp, 0), 1) }
    }
    return t
}
private func cbrtf(_ x: Float) -> Float { (x < 0 ? -1 : 1) * pow(abs(x), 1.0 / 3.0) }

private func quadDistance(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ q: SIMD2<Float>, _ straight2: Float, _ bestT: inout Float) -> Float {
    let d = -q
    let aa = dot(a, a), bb = dot(b, b)
    var best = dist2(d, a, b, 0); bestT = 0
    let d1 = dist2(d, a, b, 1); if d1 < best { best = d1; bestT = 1 }
    var cand: [Float] = []
    let chord = 2 * a + b, cc = dot(chord, chord)
    if cc > 1e-20 { cand.append(min(max(-dot(d, chord) / cc, 0), 1)) }
    if bb > straight2 && bb > 1e-6 * aa && bb > 1e-20 {
        let k = 1 / bb, A = 3 * dot(a, b) * k, B = (2 * aa + dot(d, b)) * k, C = dot(a, d) * k
        let p = B - A * A / 3, qq = 2 * A * A * A / 27 - A * B / 3 + C, shift = -A / 3
        let h = qq * qq / 4 + p * p * p / 27
        if h >= 0 {
            let s = h.squareRoot(); cand.append(cbrtf(-qq / 2 + s) + cbrtf(-qq / 2 - s) + shift)
        } else {
            let m = 2 * (-p / 3).squareRoot()
            let arg = min(max((3 * qq / (2 * p)) * (-3 / p).squareRoot(), -1), 1)
            let th = acos(arg) / 3
            cand += [m * cos(th) + shift, m * cos(th - 2.0943951024) + shift, m * cos(th - 4.1887902048) + shift]
        }
    }
    for c in cand {
        let t = polish(d, a, b, min(max(c, 0), 1)), dt = dist2(d, a, b, t)
        if dt < best { best = dt; bestT = t }
    }
    return best.squareRoot()
}

private func gpuSD(_ s: QuadSegment, _ pos: CGPoint, pixel: Float) -> Float {
    let p0 = f2(Float(s.p0.x), Float(s.p0.y))
    let a0 = f2(Float(s.p1.x - s.p0.x), Float(s.p1.y - s.p0.y))
    let b0 = f2(Float(s.p0.x - 2 * s.p1.x + s.p2.x), Float(s.p0.y - 2 * s.p1.y + s.p2.y))
    let q = f2(Float(pos.x), Float(pos.y)) - p0
    let straight = 0.25 * pixel
    var t: Float = 0
    let r0 = Float(s.r0), r1 = Float(s.r1), r2 = Float(s.r2)
    // inkSweptCircle: the circle of the sweep beside the nearest point where the radius changes.
    func swept(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ q: SIMD2<Float>, _ dist: Float, _ t: Float,
               _ sd: inout Float, _ n: inout SIMD2<Float>) {
        let tv = a + t * b, speed = 2 * (tv * tv).sum().squareRoot()
        guard speed >= 1e-6, dist > 0 else { return }
        let m = 2 * ((1 - t) * (r1 - r0) + t * (r2 - r1)) / speed
        guard abs(m) >= 1e-3 else { return }
        let mm = min(abs(m), 0.9)
        let t2 = min(max(t + (m > 0 ? 1 : -1) * mm * dist / (1 - mm * mm).squareRoot() / speed, 1e-3), 1 - 1e-3)
        let v = q - t2 * (2 * a + t2 * b), l = (v * v).sum().squareRoot(), w = 1 - t2
        let d2 = l - (w * w * r0 + 2 * w * t2 * r1 + t2 * t2 * r2)
        if d2 < sd, l > 1e-6 { sd = d2; n = v / l }
    }
    guard s.nibRatio < 1 else {
        let d = quadDistance(a0, b0, q, straight * straight, &t); let w = 1 - t
        var sd = d - (w * w * r0 + 2 * w * t * r1 + t * t * r2), n0 = f2(0, 0)
        swept(a0, b0, q, d, t, &sd, &n0)
        return sd
    }
    // As the GPU gets them: InkRenderer.nibFlags (16-bit 1 - ratio) and nibBits (cos, sin as snorm16, read back
    // as Metal's unpack_snorm2x16_to_float: max(v / 32767, -1)).
    let hi = UInt32(min(max(((1 - max(s.nibRatio, 0.01)) * 65535).rounded(), 1), 65535))
    let k = max(1 - Float(hi) / 65535, 0.01)
    func snorm(_ v: Float) -> Float { max(Float(Int16((min(max(v, -1), 1) * 32767).rounded())) / 32767, -1) }
    let mi = f2(snorm(cos(s.nibAngle)), snorm(sin(s.nibAngle))), ma = f2(-mi.y, mi.x)
    func m(_ v: SIMD2<Float>) -> SIMD2<Float> { f2(dot(v, ma), dot(v, mi) / k) }
    let mq = m(q), a = m(a0), b = m(b0)
    let dist = quadDistance(a, b, mq, straight * straight, &t); let w = 1 - t
    var sd = dist - (w * w * r0 + 2 * w * t * r1 + t * t * r2)
    let tg = a + t * b, tl = (tg * tg).sum().squareRoot()
    var n: SIMD2<Float>
    if t > 0, t < 1, tl > 1e-6 { n = f2(-tg.y, tg.x) / tl }
    else if dist > 1e-6 { n = (mq - t * (2 * a + t * b)) / dist }
    else { return sd * k }
    swept(a, b, mq, dist, t, &sd, &n)
    let g = n.x * ma + (n.y / k) * mi
    return sd / max((g * g).sum().squareRoot(), 1e-6)
}

/// The vertex stage's oriented box (inkStrokeVertex) in Float: whether the pixel centre `pos` is inside.
private func gpuBox(_ s: QuadSegment, _ pos: CGPoint, pixel: Float, ramp: Float) -> Bool {
    let p0 = f2(Float(s.p0.x), Float(s.p0.y))
    let a = f2(Float(s.p1.x - s.p0.x), Float(s.p1.y - s.p0.y))
    let b = f2(Float(s.p0.x - 2 * s.p1.x + s.p2.x), Float(s.p0.y - 2 * s.p1.y + s.p2.y))
    let q1 = a, q2 = 2 * a + b
    let cl = (q2 * q2).sum().squareRoot()
    let ax = cl > 1e-6 ? q2 / cl : f2(1, 0), ay = f2(-ax.y, ax.x)
    let c1 = f2(dot(q1, ax), dot(q1, ay)), c2 = f2(cl > 1e-6 ? cl : dot(q2, ax), dot(q2, ay))
    let lo = pointwiseMin(f2(0, 0), pointwiseMin(c1, c2)), hi = pointwiseMax(f2(0, 0), pointwiseMax(c1, c2))
    let grow = max(Float(s.r0), max(Float(s.r1), Float(s.r2))) + (0.5 * ramp + 1) * pixel
    let v = f2(Float(pos.x), Float(pos.y)) - p0, u = f2(dot(v, ax), dot(v, ay))
    return u.x >= lo.x - grow && u.x <= hi.x + grow && u.y >= lo.y - grow && u.y <= hi.y + grow
}

/// Strokes of one case: 8 straight lines, then curves (circle, wave, spiral, zigzag) whose Pencil roll turns
/// through the stroke (React to Pen Rotation on), so the nib angle changes inside and between pieces.
private func strokes(flatness: Double, page: Double) -> [EngineStroke] {
    let width = SlotWidths.pressurePenWidth(.fountain, slotPoints: 4.5, pageWidth: page)
    let style = StrokeStyle(tool: .fountainPen, color: .inkBlack, width: width, feel: InkFeel(tipFlatness: flatness),
                            followsRoll: true)
    var paths: [(path: (Double) -> (Double, Double), roll: (Double) -> Double)] = []
    for k in 0..<8 {
        let a = Double(k) * .pi / 8, cx = 90 + Double(k % 4) * 140, cy = 110 + Double(k / 4) * 150
        paths.append(({ u in (cx + 55 * (2 * u - 1) * cos(a), cy + 55 * (2 * u - 1) * sin(a)) }, { _ in 0 }))
    }
    paths.append(({ u in (130 + 60 * cos(2 * .pi * u), 450 + 60 * sin(2 * .pi * u)) }, { u in 2 * .pi * u }))
    paths.append(({ u in (230 + 160 * u, 440 + 30 * sin(3 * 2 * .pi * u)) }, { u in -3 * u }))
    paths.append(({ u in (480 + (10 + 50 * u) * cos(5 * u * 2), 450 + (10 + 50 * u) * sin(5 * u * 2)) }, { u in 1.5 * sin(6 * u) }))
    paths.append(({ u in (80 + 480 * u, 580 + 35 * (abs((u * 10).truncatingRemainder(dividingBy: 2) - 1) * 2 - 1)) },
                  { u in 4 * u }))
    return paths.enumerated().map { i, c in
        let s = SyntheticInk.stroke(name: "n", duration: 0.8, jitter: 0, seed: UInt64(i + 1), path: c.path)
        var b = StrokeBuilder(style: style, tuning: .tunedFountainPen(pageWidth: page))
        let t0 = s.samples.first?.t ?? 0, t1 = s.samples.last?.t ?? 1
        for var x in s.samples {
            x.roll = c.roll((x.t - t0) / max(t1 - t0, 1e-9))
            b.add([x])
        }
        return b.finish()!
    }
}

@Suite struct FloatNibTwinTests {
    @Test(arguments: [0.0, 1.0 / 3, 2.0 / 3, 1.0]) func floatAgainstDouble(flatness: Double) {
        let page = 612.0, density = 4.0 / 3.0, px = 1 / density
        let all = strokes(flatness: flatness, page: page)
        let w = 816, h = 860
        // CPU twin, as D8 and the export draw.
        var cpu = InkBitmap(width: w, height: h, fill: (255, 255, 255))
        SDFRasterizer.draw(all, into: &cpu, origin: .zero, scale: density)
        // GPU port: each piece over its box's pixels, coverage and owner rule in Float, one stroke's fragments
        // composed as 1 - product(1 - c), source-over in stroke order.
        var gpu = [Double](repeating: 255, count: w * h * 3)
        let ramp = Float(InkEdge.rampPixels)
        for st in all {
            let segs = st.segments
            var keep = [Double](repeating: 1, count: w * h)
            for (i, sg) in segs.enumerated() {
                // Every pixel the turned box can reach (sqrt 2 x its margin past the control points).
                let m = (sg.maxRadius + (0.5 * Double(ramp) + 1) * px) * 2.squareRoot() - sg.maxRadius + px
                let bb = sg.bounds.insetBy(dx: -m, dy: -m)
                for y in max(0, Int(bb.minY * density))...min(h - 1, Int(bb.maxY * density)) {
                    for x in max(0, Int(bb.minX * density))...min(w - 1, Int(bb.maxX * density)) {
                        let p = CGPoint(x: (Double(x) + 0.5) * px, y: (Double(y) + 0.5) * px)
                        guard gpuBox(sg, p, pixel: Float(px), ramp: ramp) else { continue }
                        let d = gpuSD(sg, p, pixel: Float(px))
                        let r01 = min(max(0.5 - d / (ramp * Float(px)), 0), 1)
                        let c = Double(r01 * r01 * (3 - 2 * r01))
                        guard c > 0 else { continue }
                        if c < 1 {
                            if i > 0, !(d < gpuSD(segs[i - 1], p, pixel: Float(px))) { continue }
                            if i + 1 < segs.count, !(d <= gpuSD(segs[i + 1], p, pixel: Float(px))) { continue }
                        }
                        keep[y * w + x] *= 1 - c
                    }
                }
            }
            let col = [st.color.r, st.color.g, st.color.b].map { $0 * 255 }
            for i in 0..<(w * h) where keep[i] < 1 {
                for ch in 0..<3 { gpu[i * 3 + ch] = col[ch] * (1 - keep[i]) + gpu[i * 3 + ch] * keep[i] }
            }
        }
        var ink = 0, bad = 0, samples: [String] = []
        for i in 0..<(w * h) {
            let c = Double(cpu.rgba[i * 4]), g = gpu[i * 3].rounded()
            guard c < 255 || g < 255 else { continue }
            ink += 1
            if abs(c - g) > 8 {
                bad += 1
                if samples.count < 8 { samples.append(String(format: "px (%d,%d) cpu %.0f gpu %.0f", i % w, i / w, c, g)) }
            }
        }
        // At most 2: pieces along the points' directions (`QuadFitter`) join smoothly, so beside a joint two
        // neighbours' distances can agree to 1e-5 pt, and Float and Double then order them differently in the
        // neighbour rule (one edge pixel in 26,000 to 30,000 here, seen at 10 to 40 levels).
        #expect(bad <= 2, "\(bad) of \(ink) ink pixels differ by more than 8 levels: \(samples)")
        #expect(ink > 20000)
    }
}

