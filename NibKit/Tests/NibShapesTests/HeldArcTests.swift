import Foundation
import Testing
@testable import NibShapes

/// fix/c-arcs-stay-open, #33 review: held arcs drawn the way a Pencil samples them (240 Hz, slow, jittery), where
/// the raw samples' jitter used to make a C's gap look small. The generator is the reviewer's sweep (a held arc
/// of a given sweep, wobble, Gaussian jitter, a 0.6 s hold at the end).
@Suite struct HeldArcTests {
    /// One held arc of `degrees`, radius `radius` and `aspect`, drawn at `speed` pt/s, sampled at `hz` with `jitter`.
    static func heldArc(degrees: Double, radius: Double, aspect: Double, speed: Double, hz: Double, jitter: Double,
                        _ r: inout Rand) -> [ShapeSample] {
        let a0 = r.uniform(0...6.28), dir: Double = r.chance(0.5) ? 1 : -1
        let sweep = degrees * .pi / 180, arcLength = sweep * radius, step = speed / hz
        let f1 = r.uniform(1.5...3.5), ph = r.uniform(0...6.28), wobble = r.uniform(0.003...0.015) * 2 * radius
        var out: [ShapeSample] = []
        var t = 0.0, s = 0.0
        func add(_ a: Double, _ rr: Double) {
            out.append(ShapeSample(x: 400 + radius * rr * cos(a) + r.gauss(jitter),
                                   y: 400 + radius * aspect * rr * sin(a) + r.gauss(jitter), t: t))
            t += 1 / hz
        }
        while s <= arcLength {
            let u = s / arcLength
            add(a0 + dir * sweep * u, 1 + wobble / radius * sin(2 * .pi * f1 * u + ph))
            s += max(0.05, step * min(1, max(0.08, (arcLength - s) / 10)))
        }
        add(a0 + dir * sweep, 1)
        let last = out[out.count - 1]
        for _ in 0..<Int(0.6 * hz) {
            t += 1 / hz
            out.append(ShapeSample(x: last.x + r.gauss(max(0.1, jitter / 2)), y: last.y + r.gauss(max(0.1, jitter / 2)), t: t))
        }
        return out
    }

    /// Of `n` held arcs per radius (15, 40, 120 pt), how many snapped to a circle or an ellipse.
    static func closed(degrees: ClosedRange<Double>, speed: Double, jitter: Double, n: Int, seed: UInt64) -> Int {
        var r = Rand(seed)
        var options = ShapeOptions()
        options.holdRadius = 8
        var count = 0
        for radius in [15.0, 40.0, 120.0] {
            for _ in 0..<n {
                let s = heldArc(degrees: r.uniform(degrees), radius: radius, aspect: r.uniform(0.88...1), speed: speed,
                                hz: 240, jitter: jitter, &r)
                let kind = ShapeRecognizer.recognize(s, options: options).kind
                if kind == .circle || kind == .ellipse { count += 1 }
            }
        }
        return count
    }

    /// A slow (100 pt/s), jittery (0.5 pt) held C of 300 degrees stays open: under 5% close. Before the gap was
    /// measured on the resampled loop, 30 to 43% closed, as with no limit at all.
    @Test func slowJitteryHeldCStaysOpen() {
        let n = 60, c = Self.closed(degrees: 300...300, speed: 100, jitter: 0.5, n: n, seed: 33_300)
        print("HELD-ARC slow jittery C 300: \(c) of \(3 * n) closed")
        #expect(Double(c) < 0.05 * Double(3 * n), "\(c) of \(3 * n) slow jittery 300 degree Cs closed")
    }

    /// A held circle that leaves a gap of up to 10% (324 to 360 degrees) snaps every time, slow and jittery or fast.
    @Test(arguments: [(100.0, 0.5), (100.0, 0.2), (800.0, 0.2)])
    func heldCircleWithASmallGapSnaps(speed: Double, jitter: Double) {
        let n = 40, c = Self.closed(degrees: 324...360, speed: speed, jitter: jitter, n: n, seed: 33_360)
        print("HELD-ARC circle gap 0-10% v\(Int(speed)) j\(jitter): \(c) of \(3 * n) closed")
        #expect(c == 3 * n, "only \(c) of \(3 * n) held circles with a small gap snapped")
    }
}
