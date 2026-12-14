import CoreGraphics
import Foundation
import Testing
@testable import NibEditing

/// Thin spikes stuck out of a wide strip's outline while it was drawn in tight loops.
@Suite struct TapeLookTests {
    /// Hand-like scribbles: loops tighter than the strip is wide, with 240 Hz jitter, at three
    /// widths; the strip as the live preview makes it (`TapeLine`, every point, no minimum length).
    static func strips() -> [(name: String, width: CGFloat, line: [CGPoint])] {
        var out: [(String, CGFloat, [CGPoint])] = []
        var seed: UInt64 = 2026_11_13
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53) - 0.5
        }
        for width in [21.0, 36.0, 60.0] {
            for (name, loop) in [("loops", 18.0), ("tight loops", 9.0), ("zigzag", 0.0)] {
                var tape = TapeLine(width: width)
                let n = 480
                for i in 0...n {
                    let u = Double(i) / Double(n)
                    let p: CGPoint
                    if loop > 0 {
                        let a = u * 2 * .pi * 5
                        p = CGPoint(x: 100 + 260 * u + loop * cos(a) + noise() * 0.6, y: 200 + loop * 1.3 * sin(a) + noise() * 0.6)
                    } else {
                        let k = u * 9, f = k - floor(k)
                        p = CGPoint(x: 100 + 200 * u + noise() * 0.6, y: 200 + (Int(k) % 2 == 0 ? f : 1 - f) * 25 + noise() * 0.6)
                    }
                    tape.append(p)
                }
                if let line = tape.strip(straight: false, minimumLength: 0) { out.append(("\(name) \(Int(width))", width, line)) }
            }
        }
        return out
    }

    /// No point of the drawn edge is farther from the centre line than half the strip's width (plus 0.5 pt for
    /// the round joins' curve sampling). Fails with the old layer's miter join (`edgeJoin = .miter`): spikes of
    /// 10 to 20 pt on these strips.
    @Test func edgeStaysWithinHalfTheWidth() {
        for s in Self.strips() {
            guard let edge = TapeLook.drawnEdge(along: s.line, width: s.width) else { Issue.record("\(s.name): no edge"); continue }
            let over = TapeLook.overshoot(edge, centre: s.line, width: s.width)
            #expect(over <= 0.5, "\(s.name): the edge reaches \(over) pt past the strip")
        }
    }

    /// The cause, kept as a check of the measure: the same strips stroked as the live layer did before (miter join,
    /// limit 10) reach far past the strip.
    @Test func oldMiterEdgeSpikes() {
        let worst = Self.strips().map { s -> CGFloat in
            guard let edge = TapeLook.drawnEdge(along: s.line, width: s.width, join: .miter, cap: .butt) else { return 0 }
            return TapeLook.overshoot(edge, centre: s.line, width: s.width)
        }.max() ?? 0
        print("tape old miter edge: worst overshoot \(worst) pt")
        #expect(worst > 3)
    }

    /// The app's live and finished strip layers take their join and cap from `layerJoin` and `layerCap`, which
    /// follow `edgeJoin` and `edgeCap`: the edge measured above is the one the app strokes.
    @Test func layersUseTheEdgeJoinAndCap() {
        #expect(TapeLook.layerJoin == .round)
        #expect(TapeLook.layerCap == .round)
    }
}
