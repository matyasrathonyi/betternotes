import CoreGraphics
import Foundation
import NibStroke

/// A straight line drawn along the ruler: as wide after the lift as the live line was while drawing, at
/// every angle (before, ruler lines came out thinner).
///
/// Before, every ruler line was a PencilKit stroke of the tool's PencilKit ink with the same tilt at every
/// point (azimuth 0, upright). The brush pen's PencilKit ink is `.fountainPen`, a flat nib at the point's
/// azimuth: on a level line that nib lies along the line and draws edge on, a hairline (0.50 against 1.50
/// for the round inks at the same width, measured on macOS 27.2). The pens
/// that draw with Nib Ink now get a Nib Ink line, and a PencilKit fountain pen line turns its nib across
/// the line.
public enum RulerLine {
    /// Points every `spacing` page points from `a` to `b`, both ends included, so the line erases and
    /// selects like a drawn one.
    public static func points(from a: CGPoint, to b: CGPoint, spacing: Double = 4) -> [CGPoint] {
        let n = max(2, Int(hypot(b.x - a.x, b.y - a.y) / max(spacing, 0.01)) + 1)
        return (0..<n).map { i in
            let t = CGFloat(i) / CGFloat(n - 1)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    /// The Nib Ink line of `style` from `a` to `b` (page points): every point at the style's radius with a
    /// round nib, so the line is `style.width` wide from end to end at any angle, the width the ruler's live
    /// line shows. Force 1 and an upright pen (a Pencil stroke, not a finger one, for the pencil's grain).
    public static func engineStroke(from a: CGPoint, to b: CGPoint, style: StrokeStyle) -> EngineStroke {
        let r = BallPen.radius(width: style.width)
        let pts = points(from: a, to: b).enumerated().map { i, p in
            StrokePoint(x: Double(p.x), y: Double(p.y), t: Double(i) / 240, r: r, force: 1)
        }
        // On the ink file's grid (InkGrid): the line drawn now is the one read back.
        return InkGrid.snapped(EngineStroke(tool: style.tool, color: style.color, width: style.width, points: pts, nibRatio: 1))
    }

}
