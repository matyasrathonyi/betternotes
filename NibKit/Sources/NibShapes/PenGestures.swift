import CoreGraphics
import Foundation

/// Pen Gestures: `Scribble to Erase` and `Circle to Lasso`.
/// Pure geometry on a finished stroke's points (page space), so it is host tested; the editor
/// decides what to do with the answer.
public enum PenGestures {
    /// A scribble: a back-and-forth zigzag over something. The path is much longer than its box is
    /// wide, it turns back on itself many times, and it is not tiny.
    public static func isScribble(_ points: [CGPoint]) -> Bool {
        guard points.count >= 12 else { return false }
        let xs = points.map(\.x), ys = points.map(\.y)
        let w = xs.max()! - xs.min()!, h = ys.max()! - ys.min()!
        let diagonal = hypot(w, h)
        guard diagonal >= 18 else { return false }
        var length: CGFloat = 0
        for i in 1..<points.count { length += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
        guard length >= diagonal * 3.2 else { return false }
        // Reversals along either axis, counting only swings over most of the box (a zigzag over a
        // word turns back across it; letters turn back by less).
        func reversals(_ along: [CGFloat], extent: CGFloat) -> Int {
            let minSwing = max(6, extent * 0.5)
            var hi = along[0], lo = along[0], dir = 0, count = 0
            for v in along.dropFirst() {
                switch dir {
                case 0:
                    hi = max(hi, v); lo = min(lo, v)
                    if hi - lo > minSwing { dir = v == hi ? 1 : -1; hi = v; lo = v }
                case 1:
                    if v > hi { hi = v } else if hi - v > minSwing { count += 1; dir = -1; lo = v }
                default:
                    if v < lo { lo = v } else if v - lo > minSwing { count += 1; dir = 1; hi = v }
                }
            }
            return count
        }
        return max(reversals(points.map(\.x), extent: w), reversals(points.map(\.y), extent: h)) >= 4
    }

    /// The share of `stroke`'s points (page space) that lie inside the scribble's covered area: the
    /// scribble's points thickened by `reach`. A stroke counts as scribbled out from 0.5 up.
    public static func coverage(of stroke: [CGPoint], by scribble: [CGPoint], reach: CGFloat) -> Double {
        guard !stroke.isEmpty, scribble.count >= 2 else { return 0 }
        let path = CGMutablePath()
        path.addLines(between: scribble)
        let area = path.copy(strokingWithWidth: reach * 2, lineCap: .round, lineJoin: .round, miterLimit: 4)
        let box = area.boundingBoxOfPath
        // Inside the scribble's hull counts too: a zigzag over a word covers the gaps between its turns.
        let hull = convexHull(scribble)
        let hullPath = CGMutablePath()
        if hull.count >= 3 { hullPath.addLines(between: hull); hullPath.closeSubpath() }
        var inside = 0
        for p in stroke where box.contains(p) {
            if area.contains(p) || hullPath.contains(p) { inside += 1 }
        }
        return Double(inside) / Double(stroke.count)
    }

    /// Andrew's monotone chain.
    static func convexHull(_ pts: [CGPoint]) -> [CGPoint] {
        let s = pts.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard s.count >= 3 else { return s }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [CGPoint] = []
        for p in s {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [CGPoint] = []
        for p in s.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}

/// The Pen Gestures page's switches: `Scribble to Erase`, `Erase Shapes and
/// Highlighter`, `Circle to Lasso`. Saved per user; the editor's ink path reads them.
public struct PenGestureSettings: Codable, Sendable, Equatable {
    public var scribbleToErase: Bool
    public var eraseShapesAndHighlighter: Bool
    public var circleToLasso: Bool

    public init(scribbleToErase: Bool = true, eraseShapesAndHighlighter: Bool = true, circleToLasso: Bool = true) { // On by default
        self.scribbleToErase = scribbleToErase
        self.eraseShapesAndHighlighter = eraseShapesAndHighlighter
        self.circleToLasso = circleToLasso
    }

    /// The Scribble to Erase caption.
    public static let scribbleCaption = "Erase handwriting and drawings by scribbling over it"

    public static let key = "editorPenGestures"

    public static func load(_ defaults: UserDefaults = .standard) -> PenGestureSettings {
        guard let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(PenGestureSettings.self, from: data) else {
            return PenGestureSettings()
        }
        return s
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
