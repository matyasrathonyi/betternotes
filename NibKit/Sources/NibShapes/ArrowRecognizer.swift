import CoreGraphics
import Foundation

/// An arrow drawn in one stroke, as people draw them: the shaft, then the head from its tip
/// (out along one barb, back to the tip, out along the other). Draw and Hold turns it into a straight
/// arrow; `ShapeRecognizer` alone sees an open polyline and leaves it.
public struct FittedArrow: Sendable, Equatable {
    public var start: CGPoint
    public var tip: CGPoint
    /// The two barb ends, symmetric about the shaft.
    public var barbs: [CGPoint]

    /// Points for one replacement stroke: the shaft, then barb, tip, barb, each corner repeated so a
    /// spline keeps it sharp.
    public func outline(spacing: Double = 3, cornerRepeats: Int = 3) -> [CGPoint] {
        func edge(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
            let n = max(1, Int((hypot(b.x - a.x, b.y - a.y) / max(spacing, 0.5)).rounded(.up)))
            return (0...n).map { i in
                let t = Double(i) / Double(n)
                return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
        }
        let r = max(1, cornerRepeats)
        var out = edge(start, tip)
        out += Array(repeating: tip, count: r - 1)
        out += edge(tip, barbs[0]).dropFirst()
        out += Array(repeating: barbs[0], count: r - 1)
        out += edge(barbs[0], tip).dropFirst()
        out += Array(repeating: tip, count: r - 1)
        out += edge(tip, barbs[1]).dropFirst()
        return out
    }
}

public enum ArrowRecognizer {
    /// The clean arrow `samples` show, or nil.
    public static func recognize(_ samples: [ShapeSample], options: ShapeOptions = ShapeOptions()) -> FittedArrow? {
        var raw: [Vec] = []
        for s in ShapeRecognizer.trimmingHold(samples, options: options) where raw.last != s.vec { raw.append(s.vec) }
        guard raw.count >= 4 else { return nil }
        let path = resample(raw, count: ShapeRecognizer.openSamples)
        let total = pathLength(path)
        guard total >= options.minimumSize * 2 else { return nil }
        // The tip: where the stroke first gets (about) as far from the start as it ever does. The head is
        // drawn round it and comes back to it once, a hair farther or nearer.
        let start = path[0]
        let far = path.map { distance($0, start) }
        let farthest = far.max()!
        let near = farthest - max(3, 0.03 * farthest)
        guard let first = far.firstIndex(where: { $0 >= near }) else { return nil }
        // The farthest point of that first visit (tremor makes the run outwards uneven).
        var tipIndex = first, k = first
        while k < far.count, far[k] >= near {
            if far[k] > far[tipIndex] { tipIndex = k }
            k += 1
        }
        guard tipIndex >= 8, tipIndex < path.count - 4 else { return nil }
        // Resampling cuts the corner at the tip; the drawn point there is the farthest raw one near it.
        let roughTip = path[tipIndex]
        let tip = raw.filter { distance($0, roughTip) <= 0.08 * far[tipIndex] }
            .max { distance($0, start) < distance($1, start) } ?? roughTip
        let shaftLength = distance(start, tip)
        let shaft = Array(path[...tipIndex])
        // A straight shaft (as for a line, a little looser at its far end where the head begins).
        let axis = principalAxis(shaft)
        let normal = Vec(-axis.direction.y, axis.direction.x)
        let devs = shaft.map { abs(($0 - axis.center).dot(normal)) / max(shaftLength, 1e-9) }
        guard pathLength(shaft) / shaftLength < 1.15, ShapeRecognizer.rms(devs) < options.lineTolerance * 1.3,
              devs.max()! < options.lineTolerance * 4 else { return nil }
        // The head: everything after the tip stays near it and reaches out on both sides of the shaft.
        let head = Array(path[tipIndex...])
        let back = (start - tip) * (1 / max(shaftLength, 1e-9))
        let reach = head.map { distance($0, tip) }.max()!
        guard reach >= 0.08 * shaftLength, reach <= 0.6 * shaftLength,
              pathLength(head) <= 4.5 * reach else { return nil }
        var left: (point: Vec, reach: Double)? = nil
        var right: (point: Vec, reach: Double)? = nil
        for p in head {
            let v = p - tip
            let d = v.length
            guard d >= 0.45 * reach else { continue }
            let side = back.cross(v)
            // Each barb runs back towards the start, 10 to 75 degrees off the shaft.
            let angle = acos(max(-1, min(1, v.dot(back) / d)))
            guard angle >= 10 * .pi / 180, angle <= 75 * .pi / 180 else { continue }
            if (side > 0), d > (left?.reach ?? 0) { left = (p, d) }
            if (side < 0), d > (right?.reach ?? 0) { right = (p, d) }
        }
        guard let l = left, let r = right else { return nil }
        // A clean head: symmetric barbs at their mean length and mean angle.
        func angle(_ p: Vec) -> Double { acos(max(-1, min(1, (p - tip).dot(back) / (p - tip).length))) }
        let len = (l.reach + r.reach) / 2
        let half = (angle(l.point) + angle(r.point)) / 2
        var dir = back
        // Axis snap the shaft like a line, about its tip.
        let shaftAngle = atan2(-back.y, -back.x)
        var startPoint = start
        if let snapped = ShapeRecognizer.axisSnap(shaftAngle, degrees: options.axisSnapDegrees) {
            dir = Vec(-cos(snapped), -sin(snapped))
            startPoint = tip + dir * shaftLength
        }
        let b1 = tip + dir.rotated(half) * len
        let b2 = tip + dir.rotated(-half) * len
        return FittedArrow(start: CGPoint(x: startPoint.x, y: startPoint.y), tip: CGPoint(x: tip.x, y: tip.y),
                           barbs: [CGPoint(x: b1.x, y: b1.y), CGPoint(x: b2.x, y: b2.y)])
    }
}
