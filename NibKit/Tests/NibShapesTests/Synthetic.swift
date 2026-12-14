import CoreGraphics
import Foundation
@testable import NibShapes

/// Deterministic random numbers (SplitMix64).
struct Rand: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &self) }
    mutating func gauss(_ sigma: Double) -> Double {
        let u = max(1e-12, uniform(0...1)), v = uniform(0...1)
        return sigma * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
    mutating func chance(_ p: Double) -> Bool { uniform(0...1) < p }
}

/// What a synthetic stroke was drawn as, with the true geometry.
enum Truth {
    case line(CGPoint, CGPoint)
    case circle(CGPoint, Double)
    case ellipse(CGPoint, Double, Double, Double)
    case rectangle([CGPoint])
    case triangle([CGPoint])
    case polyline
    case scribble(String)

    var kind: ShapeKind {
        switch self {
        case .line: .line
        case .circle: .circle
        case .ellipse: .ellipse
        case .rectangle: .rectangle
        case .triangle: .triangle
        case .polyline: .openPolyline
        case .scribble: .none
        }
    }
}

struct SyntheticStroke {
    var truth: Truth
    var samples: [ShapeSample]
}

/// Turns an ideal path into pen samples: uneven spacing (about 2 to 4 pt), Gaussian jitter, timestamps at
/// a varying speed, and optionally a trailing hold of half a second with sub-point tremor.
func penSamples(_ ideal: [Vec], jitter: Double, hold: Bool, _ r: inout Rand) -> [ShapeSample] {
    let dense = resample(ideal, count: max(8, Int(pathLength(ideal) / 1.0)))
    var out: [ShapeSample] = []
    var t = 0.0
    var since = 0.0
    var prev = dense[0]
    let speed = r.uniform(150...450)
    var gap = r.uniform(2...4)
    for (i, p) in dense.enumerated() {
        since += distance(prev, p)
        t += distance(prev, p) / speed
        prev = p
        if i == 0 || i == dense.count - 1 || since >= gap {
            out.append(ShapeSample(x: p.x + r.gauss(jitter), y: p.y + r.gauss(jitter), t: t))
            since = 0
            gap = r.uniform(2...4)
        }
    }
    if hold, let last = out.last {
        for k in 1...60 {
            out.append(ShapeSample(x: last.x + r.gauss(0.4), y: last.y + r.gauss(0.4), t: last.t + Double(k) / 120))
        }
    }
    return out
}

func cg(_ v: Vec) -> CGPoint { CGPoint(x: v.x, y: v.y) }

/// A closed outline walked from a random start for `turns` of its length (above 1 overdraws, below 1 leaves a gap).
func walk(_ outline: [Vec], turns: Double, startFraction: Double) -> [Vec] {
    let closed = outline + [outline[0]]
    let n = 400
    let even = resample(closed, count: n + 1).dropLast()
    let start = Int(startFraction * Double(n))
    let count = Int(turns * Double(n))
    return (0...count).map { even[(start + $0) % n] }
}

enum Synthetic {
    static func line(_ r: inout Rand) -> SyntheticStroke {
        let length = r.uniform(30...400)
        let angle = r.chance(0.3) ? r.uniform(-0.04...0.04) + Double(Int(r.uniform(0...3.99))) * .pi / 2 : r.uniform(-.pi ... .pi)
        let a = Vec(r.uniform(50...500), r.uniform(50...700))
        let dir = Vec(cos(angle), sin(angle)), normal = Vec(-dir.y, dir.x)
        let bow = r.uniform(-0.015...0.015) * length
        let ideal = (0...60).map { i -> Vec in
            let u = Double(i) / 60
            return a + dir * (u * length) + normal * (bow * sin(.pi * u))
        }
        let jitter = r.uniform(0.2...min(1.2, length / 40))
        return SyntheticStroke(truth: .line(cg(a), cg(a + dir * length)),
                               samples: penSamples(ideal, jitter: jitter, hold: r.chance(0.5), &r))
    }

    static func ellipseLike(_ r: inout Rand, circle: Bool) -> SyntheticStroke {
        let a = r.uniform(circle ? 15...150 : 30...150)
        let b = circle ? a : a * r.uniform(0.35...0.68)
        let rot = circle ? 0 : r.uniform(-.pi / 2 ... .pi / 2)
        let c = Vec(r.uniform(200...400), r.uniform(200...500))
        let wobble = r.uniform(0...0.03), phase = r.uniform(0...6.28), lobes = Double(Int(r.uniform(2...3.99)))
        let dirSign: Double = r.chance(0.5) ? 1 : -1
        let outline = (0..<200).map { i -> Vec in
            let t = dirSign * 2 * .pi * Double(i) / 200
            let k = 1 + wobble * sin(lobes * t + phase)
            return c + Vec(a * k * cos(t), b * k * sin(t)).rotated(rot)
        }
        let turns = r.chance(0.5) ? r.uniform(1.0...1.2) : r.uniform(0.92...1.0)
        let ideal = walk(outline, turns: turns, startFraction: r.uniform(0...1))
        let jitter = r.uniform(0.2...min(1.0, b / 25))
        let truth: Truth = circle ? .circle(cg(c), a) : .ellipse(cg(c), a, b, rot)
        return SyntheticStroke(truth: truth, samples: penSamples(ideal, jitter: jitter, hold: r.chance(0.5), &r))
    }

    /// Polygon outline with corners rounded by `round` points and sides bowed slightly.
    static func polygonOutline(_ corners: [Vec], round: Double, bow: Double) -> [Vec] {
        var out: [Vec] = []
        let k = corners.count
        for i in 0..<k {
            let a = corners[i], b = corners[(i + 1) % k]
            let len = distance(a, b)
            let dir = (b - a) / len, normal = Vec(-dir.y, dir.x)
            let r0 = min(round, len / 3)
            for s in stride(from: r0, through: len - r0, by: 1.0) {
                out.append(a + dir * s + normal * (bow * len * sin(.pi * s / len)))
            }
            // Rounded corner towards the next side.
            let c = corners[(i + 1) % k], next = corners[(i + 2) % k]
            let d2 = (next - c) / distance(next, c)
            let p0 = c - dir * r0, p1 = c + d2 * r0
            for j in 1..<6 {
                let u = Double(j) / 6
                let q = p0 * (1 - u) * (1 - u) + c * 2 * u * (1 - u) + p1 * u * u
                out.append(q)
            }
        }
        return out
    }

    static func rectangle(_ r: inout Rand) -> SyntheticStroke {
        let w = r.uniform(30...300)
        let h = max(20, w * r.uniform(0.3...1.0))
        let rot = r.chance(0.5) ? r.uniform(-0.05...0.05) : r.uniform(-.pi / 2 ... .pi / 2)
        let c = Vec(r.uniform(200...400), r.uniform(200...500))
        var corners = [Vec(-w / 2, -h / 2), Vec(w / 2, -h / 2), Vec(w / 2, h / 2), Vec(-w / 2, h / 2)].map { c + $0.rotated(rot) }
        if r.chance(0.5) { corners.reverse() }
        let outline = polygonOutline(corners, round: r.uniform(0...min(5, h / 8)), bow: r.uniform(-0.01...0.01))
        let turns = r.chance(0.5) ? r.uniform(1.0...1.1) : r.uniform(0.95...1.0)
        let ideal = walk(outline, turns: turns, startFraction: r.chance(0.5) ? 0 : r.uniform(0...1))
        let jitter = r.uniform(0.2...min(1.0, h / 30))
        return SyntheticStroke(truth: .rectangle(corners.map(cg)), samples: penSamples(ideal, jitter: jitter, hold: r.chance(0.5), &r))
    }

    static func triangle(_ r: inout Rand) -> SyntheticStroke {
        var corners: [Vec] = []
        repeat {
            let size = r.uniform(40...250)
            let c = Vec(r.uniform(200...400), r.uniform(200...500))
            corners = (0..<3).map { i in
                let a = Double(i) * 2 * .pi / 3 + r.uniform(-0.45...0.45)
                return c + Vec(cos(a), sin(a)) * size * r.uniform(0.6...1.0)
            }
        } while !anglesAtLeast(corners, degrees: 28)
        let outline = polygonOutline(corners, round: r.uniform(0...3), bow: r.uniform(-0.01...0.01))
        let turns = r.chance(0.5) ? r.uniform(1.0...1.1) : r.uniform(0.95...1.0)
        let ideal = walk(outline, turns: turns, startFraction: r.chance(0.5) ? 0 : r.uniform(0...1))
        return SyntheticStroke(truth: .triangle(corners.map(cg)), samples: penSamples(ideal, jitter: r.uniform(0.2...1.0), hold: r.chance(0.5), &r))
    }

    static func anglesAtLeast(_ t: [Vec], degrees: Double) -> Bool {
        (0..<3).allSatisfy { i in
            let a = t[(i + 2) % 3] - t[i], b = t[(i + 1) % 3] - t[i]
            return acos(a.dot(b) / (a.length * b.length)) >= degrees * .pi / 180
        }
    }

    /// Zigzags and one-stroke arrows: straight pieces, open.
    static func polyline(_ r: inout Rand) -> SyntheticStroke {
        var p = Vec(r.uniform(100...300), r.uniform(100...600))
        var pts = [p]
        var angle = r.uniform(-.pi ... .pi)
        let pieces = Int(r.uniform(2...4.99))
        for _ in 0..<pieces {
            let len = r.uniform(40...150)
            let q = p + Vec(cos(angle), sin(angle)) * len
            pts += resample([p, q], count: Int(len / 2)).dropFirst()
            p = q
            angle += (r.chance(0.5) ? 1 : -1) * r.uniform(1.6...2.6)
        }
        return SyntheticStroke(truth: .polyline, samples: penSamples(pts, jitter: r.uniform(0.2...0.8), hold: r.chance(0.5), &r))
    }

    /// Handwriting-like strokes that must never snap.
    static func scribble(_ r: inout Rand) -> SyntheticStroke {
        let origin = Vec(r.uniform(50...300), r.uniform(100...600))
        var ideal: [Vec] = []
        let style = Int(r.uniform(0...4.99))
        let name: String
        switch style {
        case 0:
            // Cursive loops ("eeee", "llll").
            name = "cursive"
            let loops = r.uniform(3...8), radius = r.uniform(5...14), advance = r.uniform(5...12), tall = r.uniform(1...2.5)
            ideal = stride(from: 0.0, through: loops * 2 * .pi, by: 0.08).map { s in
                origin + Vec(s / (2 * .pi) * advance * 2 + radius * sin(s), -radius * tall * (1 - cos(s)) / 2)
            }
        case 1:
            // Smooth random word-like curve: sum of sinusoids moving right.
            name = "word"
            let width = r.uniform(80...250)
            let coeffs = (0..<4).map { _ in (r.uniform(4...18), r.uniform(0.05...0.35), r.uniform(0...6.28)) }
            ideal = stride(from: 0.0, through: width, by: 1).map { x in
                var y = 0.0, dx = 0.0
                for (amp, freq, ph) in coeffs { y += amp * sin(freq * x + ph); dx += amp * 0.4 * cos(freq * 1.3 * x + ph) }
                return origin + Vec(x + dx, y)
            }
        case 2:
            // Random walk with momentum (a scribble).
            name = "walk"
            var p = origin, heading = r.uniform(-.pi ... .pi)
            for _ in 0..<Int(r.uniform(80...220)) {
                heading += r.gauss(0.35)
                p += Vec(cos(heading), sin(heading)) * 2
                ideal.append(p)
            }
        case 3:
            // Spiral of 1.5 to 3 turns.
            name = "spiral"
            let turns = r.uniform(1.5...3), r0 = r.uniform(3...10), growth = r.uniform(4...12)
            ideal = stride(from: 0.0, through: turns * 2 * .pi, by: 0.05).map { s in
                origin + Vec(cos(s), sin(s)) * (r0 + growth * s)
            }
        default:
            // Figure eight.
            name = "eight"
            let a = r.uniform(30...90)
            ideal = stride(from: 0.0, through: 2 * .pi * r.uniform(1.0...1.1), by: 0.04).map { s in
                origin + Vec(a * sin(s), a * 0.6 * sin(s) * cos(s))
            }
        }
        return SyntheticStroke(truth: .scribble(name), samples: penSamples(ideal, jitter: r.uniform(0.2...0.8), hold: r.chance(0.5), &r))
    }
}
