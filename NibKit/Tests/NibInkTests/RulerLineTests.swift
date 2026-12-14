import CoreGraphics
import Foundation
import Testing
@testable import NibInk
import NibStroke
import NibInkFile

/// A line drawn along the ruler keeps the width the live line showed, at every angle, for every tool.
@Suite struct RulerLineTests {
    static let angles: [Double] = [0, -15, 37, 90, 143, 211]

    func ends(_ degrees: Double, length: Double = 200) -> (CGPoint, CGPoint) {
        let a = degrees * .pi / 180
        let c = CGPoint(x: 300, y: 300)
        return (CGPoint(x: c.x - length / 2 * cos(a), y: c.y - length / 2 * sin(a)),
                CGPoint(x: c.x + length / 2 * cos(a), y: c.y + length / 2 * sin(a)))
    }

    /// Nib Ink: every tool's ruler line is an engine stroke, round nib, the style's width at every point, through the
    /// page file it is stored in.
    @Test func engineLineKeepsTheStyleWidthAtEveryAngle() throws {
        _ = InkHost.ready
        for tool in [EngineTool.ballPen, .fountainPen, .brushPen, .highlighter, .pencil] {
            let style = StrokeStyle(tool: tool, color: .inkBlack, width: 2.7)
            for deg in Self.angles {
                let (a, b) = ends(deg)
                let line = RulerLine.engineStroke(from: a, to: b, style: style)
                let e = try #require(try NibDrawing(fileData: NibDrawing(strokes: [line]).fileData()).strokes.first)
                #expect(e.tool == tool)
                #expect(e.nibRatio == 1)
                for p in e.points { #expect(abs(2 * p.r - 2.7) < 0.01, "\(tool) at \(deg): width \(2 * p.r)") }
                for s in e.segments {
                    for t in [0.0, 0.5, 1.0] { #expect(abs(2 * s.radius(at: t) - 2.7) < 0.01) }
                }
                let first = try #require(e.points.first), last = try #require(e.points.last)
                #expect(hypot(first.x - a.x, first.y - a.y) < 0.01 && hypot(last.x - b.x, last.y - b.y) < 0.01)
            }
        }
    }
}
