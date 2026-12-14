import CoreGraphics
import Foundation
import Testing
import NibFormat
import NibShapes
@testable import NibEditing

/// Dashed and dotted Draw Shape ink, the Shapes tool's Stroke Settings and arrowheads.
struct ShapeStrokeTests {
    @Test func dashedLineFollowsThePattern() throws {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 70, y: 0)]
        let pieces = try #require(InkSnapping.dashes(line, closed: false, dash: .dashed, width: 1))
        // 4 pt dashes every 7 pt: 10 dashes on 70 pt.
        #expect(pieces.count == 10)
        #expect(abs(pieces[0].first!.x - 0) < 1e-9 && abs(pieces[0].last!.x - 4) < 1e-9)
        #expect(abs(pieces[1].first!.x - 7) < 1e-9 && abs(pieces[1].last!.x - 11) < 1e-9)
    }

    @Test func dashesScaleWithWidth() throws {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 140, y: 0)]
        let pieces = try #require(InkSnapping.dashes(line, closed: false, dash: .dashed, width: 2))
        #expect(pieces.count == 10)
        #expect(abs(pieces[0].last!.x - 8) < 1e-9)
    }

    @Test func dottedLineHasDotsTwoWidthsApart() throws {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0)]
        let pieces = try #require(InkSnapping.dashes(line, closed: false, dash: .dotted, width: 1))
        #expect(pieces.count == 10)
        #expect(abs(pieces[1].first!.x - 2) < 1e-9)
        #expect(pieces.allSatisfy { $0.count >= 2 })
    }

    @Test func solidIsNotSplit() {
        #expect(InkSnapping.dashes([.zero, CGPoint(x: 10, y: 0)], closed: false, dash: .solid, width: 1) == nil)
    }

    @Test func closedOutlineKeepsCornersAndWholePeriods() throws {
        let square = FittedShape.rectangle(corners: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0),
                                                     CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)])
        let o = square.outline(spacing: 3)
        let pieces = try #require(InkSnapping.dashes(o.points, closed: o.closed, dash: .dashed, width: 1))
        // 400 pt at about 7 pt: 57 whole periods.
        #expect(pieces.count == 57)
        // Every point stays on the square's outline.
        for p in pieces.joined() {
            let onEdge = abs(p.x) < 1e-6 || abs(p.x - 100) < 1e-6 || abs(p.y) < 1e-6 || abs(p.y - 100) < 1e-6
            #expect(onEdge)
        }
        // A dash that runs round a corner keeps it.
        #expect(pieces.contains { $0.contains(CGPoint(x: 100, y: 0)) && $0.count >= 3 })
    }

    @Test func shapeToolStateLoadsOldSavesAndKeepsNewFields() throws {
        let old = ##"{"mode":"rectangle","width":2,"rgba":"#FF0000FF"}"##.data(using: .utf8)!
        let t = try JSONDecoder().decode(ShapeToolState.self, from: old)
        #expect(t.mode == .rectangle && t.width == 2 && t.dash == .solid && t.rounded && t.endHead == nil)
        var n = t
        n.dash = .dotted
        n.rounded = false
        n.startHead = .open
        n.endHead = .filled
        let back = try JSONDecoder().decode(ShapeToolState.self, from: JSONEncoder().encode(n))
        #expect(back == n)
        let line = n.shape(.line, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        #expect(line.stroke?.dash == .dotted && line.stroke?.rounded == false)
        #expect(line.startArrow == .open && line.endArrow == .filled && line.isArrow)
        let rect = n.shape(.rectangle, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        #expect(rect.startHead == nil && rect.endHead == nil)
    }

    @Test func arrowHeadsRoundTripAndNeedVersionTwo() throws {
        var s = ShapeToolState(startHead: .open, endHead: .open).shape(.line, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        s.points = [[0, 0], [1, 1]]
        let back = try JSONDecoder().decode(ShapeObject.self, from: JSONEncoder().encode(s))
        #expect(back.startHead == .open && back.endHead == .open)
        #expect(PageObjectEditing.version(of: .shape(back)) == 2)
        // A connector keeps its filled end head without any heads chosen.
        var c = s
        c.startHead = nil
        c.endHead = nil
        c.route = .elbow
        #expect(c.endArrow == .filled && c.startArrow == nil)
        c.arrowEnd = false
        #expect(c.endArrow == nil)
    }

    @Test func toolStateKeepsDrawShapeDash() throws {
        var t = ToolState()
        #expect(t.drawShapeDash == .solid)
        t.drawShapeDash = .dashed
        let back = try JSONDecoder().decode(ToolState.self, from: JSONEncoder().encode(t))
        #expect(back.drawShapeDash == .dashed)
    }

    /// Samples along `points` at 120 Hz over `duration`, with a little tremor.
    private func samples(_ points: [CGPoint], duration: Double, jitter: Double = 0.6) -> [ShapeSample] {
        var lengths = [0.0]
        for i in 1..<points.count { lengths.append(lengths[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)) }
        let n = max(8, Int(duration * 120))
        var out: [ShapeSample] = []
        for k in 0...n {
            let d = lengths.last! * Double(k) / Double(n)
            var i = 1
            while i < points.count - 1, lengths[i] < d { i += 1 }
            let seg = lengths[i] - lengths[i - 1]
            let t = seg > 0 ? (d - lengths[i - 1]) / seg : 0
            let wob = sin(Double(k) * 1.7) * jitter
            out.append(ShapeSample(x: points[i - 1].x + (points[i].x - points[i - 1].x) * t + wob,
                                   y: points[i - 1].y + (points[i].y - points[i - 1].y) * t - wob,
                                   t: duration * Double(k) / Double(n)))
        }
        return out
    }

    private func arrowPoints(from a: CGPoint, to b: CGPoint, head: Double = 0.22, spread: Double = 0.5) -> [CGPoint] {
        let len = hypot(b.x - a.x, b.y - a.y)
        let u = CGVector(dx: (b.x - a.x) / len, dy: (b.y - a.y) / len)
        func barb(_ sign: Double) -> CGPoint {
            let c = cos(sign * spread), s = sin(sign * spread)
            return CGPoint(x: b.x + (-u.dx * c + u.dy * s) * len * head, y: b.y + (-u.dx * s - u.dy * c) * len * head)
        }
        return [a, b, barb(1), b, barb(-1)]
    }

    @Test func arrowInOneStrokeSnaps() throws {
        for (a, b) in [(CGPoint(x: 0, y: 0), CGPoint(x: 300, y: 4)), (CGPoint(x: 50, y: 300), CGPoint(x: 250, y: 60)),
                       (CGPoint(x: 300, y: 100), CGPoint(x: 20, y: 120))] {
            for duration in [0.3, 1.2] {
                let s = samples(arrowPoints(from: a, to: b), duration: duration)
                let snap = try #require(InkSnapping.snapShape(samples: s, liftTime: duration, strokePoints: nil, requireHold: false),
                                        "arrow \(a) -> \(b) at \(duration) s")
                #expect(snap.name == "arrow")
                let arrow = try #require(snap.arrow)
                #expect(hypot(arrow.tip.x - b.x, arrow.tip.y - b.y) < 6, "tip \(arrow.tip) want \(b) at \(duration)")
                #expect(arrow.barbs.count == 2)
            }
        }
    }

    @Test func linesAndCheckMarksAreNotArrows() {
        let line = samples([CGPoint(x: 0, y: 0), CGPoint(x: 300, y: 10)], duration: 0.5)
        #expect(InkSnapping.snapShape(samples: line, liftTime: 0.5, strokePoints: nil, requireHold: false)?.name == "line")
        let check = samples([CGPoint(x: 0, y: 50), CGPoint(x: 30, y: 90), CGPoint(x: 120, y: 0)], duration: 0.5)
        #expect(ArrowRecognizer.recognize(check) == nil)
        let zigzag = samples([CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 60), CGPoint(x: 120, y: 0), CGPoint(x: 180, y: 60)], duration: 0.6)
        #expect(ArrowRecognizer.recognize(zigzag) == nil)
    }

    /// Found with real drags on the iPad: a circle stopped about 90% of the way round snaps.
    @Test func nearlyClosedCircleSnaps() {
        for turns in [0.88, 0.92] {
            let pts = (0...60).map { i -> CGPoint in
                let a = -Double.pi / 2 + 2 * .pi * turns * Double(i) / 60
                return CGPoint(x: 200 + 60 * cos(a), y: 200 + 60 * sin(a))
            }
            let s = samples(pts, duration: 0.8)
            #expect(InkSnapping.snapShape(samples: s, liftTime: 0.8, strokePoints: nil, requireHold: false)?.name == "circle",
                    "\(turns) turns")
        }
        // A C-shaped arc (three quarters) is not a circle.
        let arc = (0...60).map { i -> CGPoint in
            let a = 2 * .pi * 0.7 * Double(i) / 60
            return CGPoint(x: 200 + 60 * cos(a), y: 200 + 60 * sin(a))
        }
        #expect(InkSnapping.snapShape(samples: samples(arc, duration: 0.8), liftTime: 0.8, strokePoints: nil,
                                      requireHold: false)?.name != "circle")
    }

    /// A closed dotted outline ends on a whole period, so the gap where it closes is
    /// the same as every other (the plain pattern left a short or long last gap).
    @Test func closedDottedOutlinesHoldAWholeNumberOfPeriods() {
        let rect = CGRect(x: 10, y: 10, width: 103, height: 63)
        let path = CGPath(rect: rect, transform: nil)
        let length: CGFloat = ShapeGeometry.length(of: path)
        #expect(abs(length - 332) < 0.001)
        let plain: [CGFloat] = ShapeStyling.dashPattern(.dotted, width: 4) ?? []
        let plainPeriod: CGFloat = plain.reduce(0, +)
        let plainPeriods: CGFloat = length / plainPeriod
        #expect(abs(plainPeriods - plainPeriods.rounded()) > 0.1)
        let fitted: [CGFloat] = ShapeGeometry.fittedDash(plain, length: length)
        let period: CGFloat = fitted.reduce(0, +)
        let periods: CGFloat = length / period
        #expect(abs(periods - periods.rounded()) < 1e-6)
        #expect(abs(period - plainPeriod) <= plainPeriod / 2)
        let ellipse = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 100, height: 100), transform: nil)
        let around: CGFloat = ShapeGeometry.length(of: ellipse)
        #expect(abs(around - 100 * CGFloat.pi) < 0.5)
    }
}
