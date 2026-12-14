import Foundation
import Testing
import NibStroke

/// The predicted tail is laid along the pen's
/// curvature (`StrokeBuilder.TipTail.arc`), as long as UIKit's prediction. Synthetic input: a circle at 240 Hz with a
/// straight (linear) prediction 4.2 ms ahead each event, as UIKit's predicted touches continue the pen.
@Suite struct TipTailTests {
    static func circle(radius: Double = 20, speed: Double = 400, count: Int = 160) -> [InkSample] {
        (0..<count).map { i in
            let a = speed * Double(i) / 240 / radius
            return InkSample(x: 200 + radius * cos(a), y: 200 + radius * sin(a), t: Double(i) / 240, force: 0.5)
        }
    }

    /// Per event: how far the tail's end is from the circle, and the stroke at the lift.
    static func run(_ tail: StrokeBuilder.TipTail) -> (off: [Double], lead: [Double], builder: StrokeBuilder) {
        var tuning = StrokeBuilder.FilterTuning.tunedBallPen(pageWidth: TunedPens.pageUnits)
        tuning.tipTail = tail
        var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2.34), tuning: tuning)
        let s = circle()
        var off: [Double] = [], lead: [Double] = []
        for (i, x) in s.enumerated() {
            b.add([x])
            guard i >= 2 else { continue }
            let p = s[i - 1], h = StrokeStyle.defaultPredictionHorizon, dt = x.t - p.t
            var q = x
            q.x += (x.x - p.x) * h / dt; q.y += (x.y - p.y) * h / dt; q.t += h
            b.setPredicted([q])
            if let end = b.livePoints(includePrediction: true).last, i > 10 {
                off.append(abs(hypot(end.x - 200, end.y - 200) - 20))
                lead.append(hypot(end.x - x.x, end.y - x.y))
            }
        }
        b.dropPrediction()
        return (off, lead, b)
    }

    @Test func arcTailFollowsTheCurveWithTheSameLead() {
        let straight = Self.run(.straight), arc = Self.run(.arc)
        let so = straight.off.reduce(0, +) / Double(straight.off.count), ao = arc.off.reduce(0, +) / Double(arc.off.count)
        let sl = straight.lead.reduce(0, +) / Double(straight.lead.count), al = arc.lead.reduce(0, +) / Double(arc.lead.count)
        print(String(format: "R8 tail end off the circle: straight %.4f, arc %.4f page pt; lead %.3f / %.3f", so, ao, sl, al))
        #expect(ao < 0.3 * so)
        #expect(abs(al - sl) < 0.05 * sl)
        // At the lift the tail is gone and the live line is the finished stroke.
        var b = arc.builder
        #expect(b.livePoints(includePrediction: true) == b.committedPoints)
        let done = b.finish()!
        #expect(b.committedPoints == done.points)
    }
}
