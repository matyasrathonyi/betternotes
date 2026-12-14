import CoreGraphics
import Foundation

/// A `CGPath` as `nib.ink` path elements (a stroke's mask in a `nib.ink` document, `NibDrawing.nibInkDocument`).
public enum NibInkExporter {
    static func elements(of path: CGPath) -> [NibInkPathElement] {
        var out: [NibInkPathElement] = []
        path.applyWithBlock { el in
            let p = el.pointee.points
            switch el.pointee.type {
            case .moveToPoint: out.append(.move(p[0].x, p[0].y))
            case .addLineToPoint: out.append(.line(p[0].x, p[0].y))
            case .addQuadCurveToPoint: out.append(.quad(p[0].x, p[0].y, p[1].x, p[1].y))
            case .addCurveToPoint: out.append(.curve(p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y))
            case .closeSubpath: out.append(.close)
            @unknown default: break
            }
        }
        return out
    }
}
