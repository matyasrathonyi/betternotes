import CoreGraphics
import Foundation

/// Shapes as a quick hand draws them (for the simulator's finger): round corners, bowed sides, and
/// a close that runs a little past the start or stops short of it.
enum HandOutlines {
    /// A triangle in `r` (apex at the top) with corners rounded by `round` of the shorter side, sides
    /// bowed out by `bow` of their length, ending `closure` of the perimeter past the start (negative: short).
    static func triangle(_ r: CGRect, round: Double = 0.24, bow: Double = 0.035, closure: Double = 0.06) -> [CGPoint] {
        polygon([CGPoint(x: r.midX + r.width * 0.06, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY - r.height * 0.05)],
                round: round, bow: bow, closure: closure)
    }

    /// A hand circle: a little oval (`aspect`), its radius growing by `spiral` over the turn, `turns` round.
    static func circle(_ r: CGRect, aspect: Double = 0.82, spiral: Double = 0.03, turns: Double = 1.08) -> [CGPoint] {
        let n = 90
        return (0...n).map { i in
            let u = Double(i) / Double(n)
            let a = -Double.pi / 2 + 2 * .pi * turns * u
            let k = 1 + spiral * u
            return CGPoint(x: r.midX + r.width / 2 * k * cos(a), y: r.midY + r.height / 2 * aspect * k * sin(a))
        }
    }

    static func polygon(_ c: [CGPoint], round: Double, bow: Double, closure: Double) -> [CGPoint] {
        func d(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }
        let k = c.count
        var out: [CGPoint] = []
        for i in 0..<k {
            let a = c[i], b = c[(i + 1) % k], next = c[(i + 2) % k], prev = c[(i + k - 1) % k]
            let len = d(a, b)
            let ra = round * min(len, d(prev, a)), rb = round * min(len, d(b, next))
            let ux = (b.x - a.x) / len, uy = (b.y - a.y) / len
            // Side from the end of a's arc to the start of b's arc, bowed outwards.
            for j in 0...10 {
                let s = ra + (len - ra - rb) * Double(j) / 10
                let lift = bow * len * sin(.pi * s / len)
                out.append(CGPoint(x: a.x + ux * s + uy * lift, y: a.y + uy * s - ux * lift))
            }
            // Round corner at b.
            let vx = (next.x - b.x) / d(b, next), vy = (next.y - b.y) / d(b, next)
            let p0 = CGPoint(x: b.x - ux * rb, y: b.y - uy * rb), p1 = CGPoint(x: b.x + vx * rb, y: b.y + vy * rb)
            for j in 1..<6 {
                let t = Double(j) / 6
                out.append(CGPoint(x: p0.x * (1 - t) * (1 - t) + b.x * 2 * t * (1 - t) + p1.x * t * t,
                                   y: p0.y * (1 - t) * (1 - t) + b.y * 2 * t * (1 - t) + p1.y * t * t))
            }
        }
        // Run on past the start (or stop short of it).
        var length = 0.0
        for i in 1..<out.count { length += d(out[i - 1], out[i]) }
        let extra = closure * length
        if extra > 0 {
            var left = extra, i = 0
            while left > 0, i + 1 < out.count {
                let s = d(out[i], out[i + 1])
                if s >= left {
                    let t = left / s
                    out.append(CGPoint(x: out[i].x + (out[i + 1].x - out[i].x) * t, y: out[i].y + (out[i + 1].y - out[i].y) * t))
                    break
                }
                out.append(out[i + 1]); left -= s; i += 1
            }
        } else if extra < 0 {
            var left = -extra
            while left > 0, out.count > 2 {
                let s = d(out[out.count - 2], out[out.count - 1])
                if s > left {
                    let t = left / s
                    let a = out[out.count - 2], b = out[out.count - 1]
                    out[out.count - 1] = CGPoint(x: b.x + (a.x - b.x) * t, y: b.y + (a.y - b.y) * t)
                    break
                }
                out.removeLast(); left -= s
            }
        }
        return out
    }
}
