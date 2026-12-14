import CoreGraphics
import Foundation

/// Points along a fitted shape, ready to become a replacement stroke.
public struct ShapeOutline: Sendable, Equatable {
    /// In drawing order. Closed outlines end on their first point again.
    public var points: [CGPoint]
    public var closed: Bool
    /// Indices into `points` of sharp corners. Each corner is repeated `cornerRepeats` times in a row, so a
    /// spline through the points (PencilKit's) keeps the corner sharp instead of rounding it.
    public var corners: [Int]
}

public extension FittedShape {
    /// Points along the shape about `spacing` points apart.
    func outline(spacing: Double = 3, cornerRepeats: Int = 3) -> ShapeOutline {
        let step = max(0.5, spacing)
        switch self {
        case let .line(start, end):
            let a = Vec(start.x, start.y), b = Vec(end.x, end.y)
            return ShapeOutline(points: edge(a, b, step: step, includeEnd: true), closed: false, corners: [])

        case let .circle(center, radius):
            return ellipseOutline(center: Vec(center.x, center.y), a: radius, b: radius, rotation: 0, step: step)

        case let .ellipse(center, rx, ry, rotation):
            return ellipseOutline(center: Vec(center.x, center.y), a: rx, b: ry, rotation: rotation, step: step)

        case let .rectangle(corners), let .triangle(corners):
            let c = corners.map { Vec($0.x, $0.y) }
            var points: [CGPoint] = []
            var cornerIdx: [Int] = []
            let repeats = max(1, cornerRepeats)
            for i in c.indices {
                cornerIdx.append(points.count)
                for _ in 1..<repeats { points.append(CGPoint(x: c[i].x, y: c[i].y)) }
                points += edge(c[i], c[(i + 1) % c.count], step: step, includeEnd: false)
            }
            cornerIdx.append(points.count)
            for _ in 0..<repeats { points.append(CGPoint(x: c[0].x, y: c[0].y)) }
            return ShapeOutline(points: points, closed: true, corners: cornerIdx)
        }
    }
}

/// Points from `a` towards `b` about `step` apart; `a` included, `b` only when `includeEnd`.
private func edge(_ a: Vec, _ b: Vec, step: Double, includeEnd: Bool) -> [CGPoint] {
    let n = max(1, Int((distance(a, b) / step).rounded(.up)))
    var out: [CGPoint] = []
    for i in 0..<(includeEnd ? n + 1 : n) {
        let p = a + (b - a) * (Double(i) / Double(n))
        out.append(CGPoint(x: p.x, y: p.y))
    }
    return out
}

private func ellipseOutline(center: Vec, a: Double, b: Double, rotation: Double, step: Double) -> ShapeOutline {
    // Ramanujan's perimeter approximation.
    let h = ((a - b) * (a - b)) / ((a + b) * (a + b))
    let perimeter = Double.pi * (a + b) * (1 + 3 * h / (10 + (4 - 3 * h).squareRoot()))
    let n = max(24, Int((perimeter / step).rounded(.up)))
    var points: [CGPoint] = []
    for i in 0...n {
        let t = 2 * Double.pi * Double(i) / Double(n)
        let p = center + Vec(a * cos(t), b * sin(t)).rotated(rotation)
        points.append(CGPoint(x: p.x, y: p.y))
    }
    return ShapeOutline(points: points, closed: true, corners: [])
}
