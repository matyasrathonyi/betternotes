import CoreGraphics
import Foundation
import Testing
@testable import NibEditing

/// The lasso outline closes without hooks and a shape's corner resizes freely.
@Suite struct LassoOutlineAndResizeTests {
    /// A crescent lasso like IMG_0072: from the top around the left to the bottom, 2 pt apart, ending
    /// far from where it started (the outline closes with a long chord).
    func crescent() -> [CGPoint] {
        stride(from: -CGFloat.pi / 2, through: CGFloat.pi / 2, by: 0.02).map { a in
            CGPoint(x: 200 - 60 * cos(a), y: 200 + 100 * sin(a))
        }
    }

    func box(_ pts: [CGPoint]) -> CGRect {
        pts.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    @Test func outlineOfAnOpenLassoMakesNoHooksAtItsEnds() {
        let pts = crescent()
        let raw = box(pts)
        let outline = LassoGeometry.lassoOutline(pts)
        #expect(outline.first == pts.first)
        #expect(outline.last == pts.last)
        // No point runs past the stroke's own extent (the hooks went beyond its ends).
        let b = box(outline)
        #expect(b.minY >= raw.minY - 0.5 && b.maxY <= raw.maxY + 0.5)
        #expect(b.minX >= raw.minX - 0.5 && b.maxX <= raw.maxX + 0.5)
        // The closed curve of `smoothed` is what drew the hooks.
        let old = box(LassoGeometry.smoothed(pts))
        #expect(old.maxX > raw.maxX + 2 || old.minY < raw.minY - 2 || old.maxY > raw.maxY + 2)
    }

    /// Points 2 pt apart along the corners `c`.
    func path(_ c: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for (a, b) in zip(c, c.dropFirst()) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 2))
            for k in 0..<n { out.append(CGPoint(x: a.x + (b.x - a.x) * CGFloat(k) / CGFloat(n), y: a.y + (b.y - a.y) * CGFloat(k) / CGFloat(n))) }
        }
        return out + [c.last!]
    }

    @Test func overshootPastTheStartIsCutAtTheCrossing() {
        // Down from above the box, round it, and on past the start: the end crosses the first leg at (51, 0).
        let pts = path([CGPoint(x: 51, y: -20), CGPoint(x: 51, y: 10), CGPoint(x: 100, y: 10), CGPoint(x: 100, y: 100),
                        CGPoint(x: 0, y: 100), CGPoint(x: 0, y: 0), CGPoint(x: 80, y: 0)])
        let loop = LassoGeometry.trimmedLoop(pts)
        #expect(hypot(loop[0].x - 51, loop[0].y) < 0.01)
        #expect(hypot(loop.last!.x - 51, loop.last!.y) < 2.5)
        #expect(loop.count < pts.count - 20)
        // Not crossing: unchanged.
        let open = path([CGPoint(x: 51, y: 10), CGPoint(x: 100, y: 10), CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)])
        #expect(LassoGeometry.trimmedLoop(open) == open)
    }

    @Test func smoothedOpenStaysOnStraightLines() {
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 2, y: 0), CGPoint(x: 4, y: 0), CGPoint(x: 100, y: 0)]
        for p in LassoGeometry.smoothedOpen(pts) {
            #expect(abs(p.y) < 0.0001)
            #expect(p.x >= -0.0001 && p.x <= 100.0001)
        }
    }

    @Test func cornerResizeOfAShapeIsFree() {
        let b = CGRect(x: 100, y: 100, width: 200, height: 100)
        let t = SelectionTransform.resizeFree(b, corner: .bottomRight, to: CGPoint(x: 500, y: 150))
        let r = b.applying(t)
        #expect(abs(r.minX - 100) < 0.001 && abs(r.minY - 100) < 0.001)
        #expect(abs(r.width - 400) < 0.001)
        #expect(abs(r.height - 50) < 0.001)
        // Never flipped, never below the minimum side.
        let tiny = b.applying(SelectionTransform.resizeFree(b, corner: .bottomRight, to: CGPoint(x: 0, y: 0), minSide: 12))
        #expect(abs(tiny.width - 12) < 0.001 && abs(tiny.height - 12) < 0.001)
        // From the centre (Option): both sides grow around it.
        let c = b.applying(SelectionTransform.resizeFree(b, corner: .topLeft, to: CGPoint(x: 50, y: 100), fromCenter: true))
        #expect(abs(c.midX - b.midX) < 0.001 && abs(c.midY - b.midY) < 0.001)
        #expect(abs(c.width - 300) < 0.001 && abs(c.height - 100) < 0.001)
    }
}
