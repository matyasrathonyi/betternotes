import CoreGraphics
import Foundation
@testable import NibShapes

/// Strokes the way a hand draws them with an Apple Pencil, not the tidy outlines of `Synthetic`. Pencil samples at
/// 240 Hz, the pen slows into corners and speeds up along sides, fast corners come out round, the end
/// misses or runs past the start, the line wobbles, and the stroke ends in a held pen that drifts a
/// little and makes a small hook as it stops.
enum HandDrawn {
    /// How a stroke is drawn (all lengths in page points).
    struct Style {
        /// Average pen speed along the path, points per second.
        var speed: Double
        /// Slowest speed in a corner as a share of `speed`.
        var cornerSlow: Double
        /// Corner rounding as a share of the shorter side next to it.
        var round: Double
        /// Low-frequency wobble as a share of the shape's size.
        var wobble: Double
        /// Sample noise (sensor jitter).
        var jitter: Double
        /// Overdraw past the start (positive) or the gap left before it (negative), as a share of the perimeter.
        var closure: Double
        /// A small hook as the pen stops (points), and the hold's slow drift (points).
        var hook: Double
        var drift: Double
        /// How long the pen rests at the end (0 for no hold).
        var hold: Double

        static func random(_ r: inout Rand, hold: Bool = true) -> Style {
            Style(speed: r.uniform(120...650), cornerSlow: r.uniform(0.15...0.6), round: r.uniform(0.02...0.28),
                  wobble: r.uniform(0.003...0.025), jitter: r.uniform(0.1...0.5),
                  closure: r.chance(0.55) ? r.uniform(0.0...0.22) : -r.uniform(0.0...0.14),
                  hook: r.uniform(0...4), drift: r.uniform(0...2.5), hold: hold ? r.uniform(0.5...0.9) : 0)
        }
    }

    /// A smooth closed path through `corners` with rounded corners, sampled every 0.5 pt, with the
    /// speed factor (1 on a side, `cornerSlow` at a corner) for each point.
    static func roundedPolygon(_ corners: [Vec], style: Style) -> (points: [Vec], speed: [Double]) {
        let k = corners.count
        var pts: [Vec] = []
        var spd: [Double] = []
        for i in 0..<k {
            let prev = corners[(i + k - 1) % k], c = corners[i], next = corners[(i + 1) % k]
            let inLen = distance(prev, c), outLen = distance(c, next)
            let r0 = style.round * min(inLen, outLen)
            let din = (c - prev) / inLen, dout = (next - c) / outLen
            // Corner arc (quadratic) from r0 before the corner to r0 after it.
            let p0 = c - din * r0, p1 = c + dout * r0
            let arcSteps = max(2, Int(r0 * 2 / 0.5))
            for j in 0...arcSteps {
                let u = Double(j) / Double(arcSteps)
                pts.append(p0 * (1 - u) * (1 - u) + c * 2 * u * (1 - u) + p1 * u * u)
                spd.append(style.cornerSlow + (1 - style.cornerSlow) * abs(2 * u - 1))
            }
            // Side to the next corner's arc.
            let nextOut = distance(next, corners[(i + 2) % k])
            let r1 = style.round * min(outLen, nextOut)
            let side = outLen - r0 - r1
            let steps = max(1, Int(side / 0.5))
            for j in 1..<steps {
                let u = Double(j) / Double(steps)
                pts.append(p1 + dout * (side * u))
                // Accelerate away from a corner and slow into the next.
                let edge = min(u, 1 - u) * side
                let ramp = min(1, edge / max(8, side * 0.25))
                spd.append(style.cornerSlow + (1 - style.cornerSlow) * ramp)
            }
        }
        return (pts, spd)
    }

    /// Walks a closed outline (with speed factors) from `start` (a share of its length) for 1 + closure
    /// of its length, adds wobble, and samples it like a Pencil: one sample per 1/240 s at the local
    /// speed, sensor jitter, then the hook and the hold.
    static func pencil(_ outline: [Vec], speed factors: [Double], start: Double, size: Double, style: Style,
                       closed: Bool, _ r: inout Rand) -> [ShapeSample] {
        let n = outline.count
        let total = closed ? n : n - 1
        let first = closed ? Int(start * Double(n)) : 0
        let count = closed ? Int((1 + style.closure) * Double(n)) : n - 1
        var path: [Vec] = []
        var spd: [Double] = []
        for j in 0...count {
            let i = closed ? (first + j) % n : min(j, total)
            path.append(outline[i]); spd.append(factors[i])
        }
        // Wobble: two slow sinusoids across the path, normal to it.
        let a1 = style.wobble * size, a2 = style.wobble * size * 0.6
        let f1 = r.uniform(1.5...3.5), f2 = r.uniform(4...7), ph1 = r.uniform(0...6.28), ph2 = r.uniform(0...6.28)
        var wobbled: [Vec] = []
        for (j, p) in path.enumerated() {
            let u = Double(j) / Double(max(1, path.count - 1))
            let q = path[min(j + 1, path.count - 1)] - path[max(j - 1, 0)]
            let len = max(q.length, 1e-9)
            let normal = Vec(-q.y / len, q.x / len)
            wobbled.append(p + normal * (a1 * sin(2 * .pi * f1 * u + ph1) + a2 * sin(2 * .pi * f2 * u + ph2)))
        }
        // Pencil sampling: 240 Hz along the path at the local speed.
        var out: [ShapeSample] = []
        var t = 0.0
        var s = 0.0
        var cum = [0.0]
        for j in 1..<wobbled.count { cum.append(cum[j - 1] + distance(wobbled[j - 1], wobbled[j])) }
        let length = cum.last!
        var j = 0
        func at(_ d: Double) -> (Vec, Double) {
            while j < wobbled.count - 2, cum[j + 1] < d { j += 1 }
            let seg = cum[j + 1] - cum[j]
            let u = seg > 0 ? (d - cum[j]) / seg : 0
            return (wobbled[j] + (wobbled[j + 1] - wobbled[j]) * u, spd[j])
        }
        while s < length {
            let (p, f) = at(s)
            out.append(ShapeSample(x: p.x + r.gauss(style.jitter), y: p.y + r.gauss(style.jitter), t: t))
            t += 1.0 / 240
            // Slows to a stop over the last 10 points when the pen is held at the end.
            let tail = style.hold > 0 ? min(1, max(0.08, (length - s) / 10)) : 1
            s += max(0.05, style.speed * f * tail / 240)
        }
        guard style.hold > 0, let last = out.last else { return out }
        // The hook: a few points sideways as the pen settles, then the drifting rest.
        let hookAngle = r.uniform(0...6.28)
        var p = Vec(last.x, last.y)
        let hookSteps = 12
        for k in 1...hookSteps {
            p += Vec(cos(hookAngle), sin(hookAngle)) * (style.hook / Double(hookSteps))
            t += 1.0 / 240
            out.append(ShapeSample(x: p.x + r.gauss(style.jitter), y: p.y + r.gauss(style.jitter), t: t))
            _ = k
        }
        let driftAngle = r.uniform(0...6.28)
        let steps = Int(style.hold * 240)
        for k in 1...steps {
            let u = Double(k) / Double(steps)
            let q = p + Vec(cos(driftAngle), sin(driftAngle)) * (style.drift * u)
            t += 1.0 / 240
            out.append(ShapeSample(x: q.x + r.gauss(0.25), y: q.y + r.gauss(0.25), t: t))
        }
        // Draw and Hold waits 0.72 s now (it was 0.4), so the pen rests `extraHold` longer
        // (0.8 to 1.2 s in all). The extra samples take their noise from their own generator: the shared one draws
        // exactly what it drew before, so every stroke is the one the earlier counts were measured on.
        // They jitter round the middle of the drawn rest, so the rest's mean (where the recogniser puts the trimmed
        // hold, `ShapeRecognizer.trimmingHold`) stays where it was.
        var still = Rand(UInt64(out.count) &* 7919)
        let rest = out.suffix(steps)
        let mid = Vec(rest.map(\.x).reduce(0, +) / Double(rest.count), rest.map(\.y).reduce(0, +) / Double(rest.count))
        for _ in 0..<Int(extraHold * 240) {
            t += 1.0 / 240
            out.append(ShapeSample(x: mid.x + still.gauss(0.25), y: mid.y + still.gauss(0.25), t: t))
        }
        return out
    }

    /// Rest added after the drawn hold (seconds).
    static let extraHold = 0.3

    static func circle(_ r: inout Rand, style: Style) -> SyntheticStroke {
        let radius = r.uniform(20...110)
        let aspect = r.uniform(0.86...1.0)
        let spiral = r.uniform(-0.08...0.08)
        let rot = r.uniform(0...3.14)
        let c = Vec(r.uniform(200...400), r.uniform(200...500))
        let dir: Double = r.chance(0.5) ? 1 : -1
        let n = Int(2 * .pi * radius / 0.5)
        let outline = (0..<n).map { i -> Vec in
            let u = Double(i) / Double(n)
            let a = dir * 2 * .pi * u
            let k = 1 + spiral * u
            return c + Vec(radius * k * cos(a), radius * aspect * k * sin(a)).rotated(rot)
        }
        let samples = pencil(outline, speed: [Double](repeating: 1, count: n), start: 0, size: 2 * radius,
                             style: style, closed: true, &r)
        return SyntheticStroke(truth: .circle(cg(c), radius), samples: samples)
    }

    static func ellipse(_ r: inout Rand, style: Style) -> SyntheticStroke {
        let a = r.uniform(35...140), b = a * r.uniform(0.35...0.65)
        let rot = r.chance(0.5) ? r.uniform(-0.06...0.06) : r.uniform(-1.5...1.5)
        let c = Vec(r.uniform(200...400), r.uniform(200...500))
        let dir: Double = r.chance(0.5) ? 1 : -1
        let n = Int(.pi * (a + b) / 0.5)
        let outline = (0..<n).map { i -> Vec in
            let t = dir * 2 * .pi * Double(i) / Double(n)
            return c + Vec(a * cos(t), b * sin(t)).rotated(rot)
        }
        let samples = pencil(outline, speed: [Double](repeating: 1, count: n), start: r.uniform(0...1), size: 2 * a,
                             style: style, closed: true, &r)
        return SyntheticStroke(truth: .ellipse(cg(c), a, b, rot), samples: samples)
    }

    static func triangle(_ r: inout Rand, style: Style) -> SyntheticStroke {
        var corners: [Vec] = []
        repeat {
            let size = r.uniform(25...130)
            let c = Vec(r.uniform(200...400), r.uniform(200...500))
            let spin = r.uniform(0...6.28)
            corners = (0..<3).map { i in
                let a = spin + Double(i) * 2 * .pi / 3 + r.uniform(-0.4...0.4)
                return c + Vec(cos(a), sin(a)) * size * r.uniform(0.7...1.0)
            }
        } while !Synthetic.anglesAtLeast(corners, degrees: 30)
        if r.chance(0.5) { corners.reverse() }
        let (outline, speed) = roundedPolygon(corners, style: style)
        // Most people start a triangle at a corner.
        let samples = pencil(outline, speed: speed, start: r.chance(0.7) ? 0 : r.uniform(0...1),
                             size: (distance(corners[0], corners[1]) + distance(corners[1], corners[2]) + distance(corners[2], corners[0])) / 3,
                             style: style, closed: true, &r)
        return SyntheticStroke(truth: .triangle(corners.map(cg)), samples: samples)
    }

    static func rectangle(_ r: inout Rand, style: Style) -> SyntheticStroke {
        let w = r.uniform(40...240), h = max(25, w * r.uniform(0.35...1.0))
        let rot = r.chance(0.7) ? r.uniform(-0.07...0.07) : r.uniform(-1.5...1.5)
        let c = Vec(r.uniform(200...400), r.uniform(200...500))
        // Hands skew rectangles a little (angles up to about 10 degrees off).
        let skew = r.uniform(-0.15...0.15)
        var corners = [Vec(-w / 2 - skew * h / 2, -h / 2), Vec(w / 2 - skew * h / 2, -h / 2),
                       Vec(w / 2 + skew * h / 2, h / 2), Vec(-w / 2 + skew * h / 2, h / 2)].map { c + $0.rotated(rot) }
        if r.chance(0.5) { corners.reverse() }
        var s = style
        s.round = min(s.round, 0.2)
        let (outline, speed) = roundedPolygon(corners, style: s)
        let samples = pencil(outline, speed: speed, start: r.chance(0.7) ? 0 : r.uniform(0...1), size: (w + h) / 2,
                             style: s, closed: true, &r)
        return SyntheticStroke(truth: .rectangle(corners.map(cg)), samples: samples)
    }

    static func line(_ r: inout Rand, style: Style) -> SyntheticStroke {
        let length = r.uniform(40...400)
        let angle = r.chance(0.4) ? r.uniform(-0.05...0.05) + Double(Int(r.uniform(0...3.99))) * .pi / 2 : r.uniform(-.pi ... .pi)
        let a = Vec(r.uniform(50...500), r.uniform(50...700))
        let dir = Vec(cos(angle), sin(angle)), normal = Vec(-dir.y, dir.x)
        let bow = r.uniform(-0.02...0.02) * length
        let n = Int(length / 0.5)
        let ideal = (0...n).map { i -> Vec in
            let u = Double(i) / Double(n)
            return a + dir * (u * length) + normal * (bow * sin(.pi * u))
        }
        let speed = (0...n).map { i -> Double in
            let u = Double(i) / Double(n)
            return 0.3 + 0.7 * min(1, min(u, 1 - u) * 6)
        }
        var s = style
        s.wobble = min(s.wobble, 0.01)
        let samples = pencil(ideal, speed: speed, start: 0, size: length, style: s, closed: false, &r)
        return SyntheticStroke(truth: .line(cg(a), cg(a + dir * length)), samples: samples)
    }
    /// A one-stroke arrow: the shaft, then out along one barb, back to the tip, out along the other.
    static func arrow(_ r: inout Rand, style: Style) -> (truth: (start: CGPoint, tip: CGPoint), samples: [ShapeSample]) {
        let length = r.uniform(60...320)
        let angle = r.chance(0.4) ? Double(Int(r.uniform(0...3.99))) * .pi / 2 + r.uniform(-0.05...0.05) : r.uniform(-.pi ... .pi)
        let a = Vec(r.uniform(150...450), r.uniform(150...600))
        let dir = Vec(cos(angle), sin(angle))
        let tip = a + dir * length
        let barb = length * r.uniform(0.12...0.3)
        let half = r.uniform(25...50) * .pi / 180
        let back = dir * -1
        let b1 = tip + back.rotated(half) * barb * r.uniform(0.85...1.15)
        let b2 = tip + back.rotated(-half) * barb * r.uniform(0.85...1.15)
        let bow = r.uniform(-0.015...0.015) * length
        let normal = Vec(-dir.y, dir.x)
        var pts: [Vec] = []
        var spd: [Double] = []
        let n = Int(length / 0.5)
        for i in 0...n {
            let u = Double(i) / Double(n)
            pts.append(a + dir * (u * length) + normal * (bow * sin(.pi * u)))
            spd.append(0.35 + 0.65 * min(1, min(u, 1 - u) * 5))
        }
        for (from, to) in [(tip, b1), (b1, tip), (tip, b2)] {
            let m = max(2, Int(distance(from, to) / 0.5))
            for i in 1...m {
                let u = Double(i) / Double(m)
                pts.append(from + (to - from) * u)
                spd.append(style.cornerSlow + (1 - style.cornerSlow) * min(1, min(u, 1 - u) * 4))
            }
        }
        var s = style
        s.wobble = min(s.wobble, 0.008)
        s.hook = min(s.hook, 2)
        let samples = pencil(pts, speed: spd, start: 0, size: length, style: s, closed: false, &r)
        return ((cg(a), cg(tip)), samples)
    }
}
