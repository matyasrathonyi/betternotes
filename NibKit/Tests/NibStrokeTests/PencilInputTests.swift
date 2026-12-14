import Foundation
import Testing
@testable import NibStroke

/// The pencil's input rules and sizes that graphite reads (`PencilGrain`, `StrokeBuilder`'s late force),
/// kept from the particle-look tests when that look was removed (graphite only).
@Suite struct PencilInputTests {
    /// PencilKit's pencil allows 16 pt; Nib Ink's pencil stops at the 8.6 pt slot (2.00 mm), and the slots keep
    /// their widths.
    @Test func widerSlotsDrawAsTheWidest() {
        #expect(PencilGrain.lineWidth(slot: 16) == PencilGrain.lineWidth(slot: 8.6))
        #expect(PencilGrain.lineWidth(slot: 1) == PencilGrain.lineWidth(slot: 2.4))
        let units = [2.4, 4.0, 7.0].map { PencilGrain.widthUnits(slot: $0) }
        #expect(zip(units, [1.5590552, 4.6771650, 7.7952757]).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func slotsAreMillimetres() {
        let mm = SlotWidths.millimetresPerUnit
        let w = [2.4, 4.0, 7.0].map { PencilGrain.widthUnits(slot: $0) * mm }
        #expect(zip(w, [0.3, 0.9, 1.5]).allSatisfy { abs($0 - $1) < 1e-4 })
    }

    @Test func forceAndFinger() {
        #expect(PencilGrain.force(0) == 0)
        #expect(PencilGrain.force(9) == 4.1666665)
        #expect(PencilGrain.isFinger(StrokePoint(x: 0, y: 0, t: 0, r: 1)))
        #expect(!PencilGrain.isFinger(StrokePoint(x: 0, y: 0, t: 0, r: 1, force: 0, altitude: 1.05)))
        #expect(!PencilGrain.isFinger(StrokePoint(x: 0, y: 0, t: 0, r: 1, force: 0.4)))
    }

    /// The stamper reads altitude and azimuth as PencilKit stores them, so the grain survives the file
    /// (PencilContainerTests checks it through PencilKit). Idempotent, and continuous across the azimuth wrap.
    @Test func storedTiltIsIdempotent() {
        let g = PencilGrain.self
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<20000 {
            let a = Double.random(in: -0.1...1.7, using: &rng), z = Double.random(in: -10...10, using: &rng)
            #expect(g.storedAltitude(g.storedAltitude(a)) == g.storedAltitude(a))
            #expect(g.storedAzimuth(g.storedAzimuth(z)) == g.storedAzimuth(z))
            #expect(abs(g.storedAltitude(min(max(a, 0), .pi / 2)) - min(max(a, 0), .pi / 2)) <= g.altitudeStep)
            let dz = remainder(g.storedAzimuth(z) - z, 2 * .pi)
            #expect(dz <= 1e-12 && dz >= -g.azimuthStep)
        }
        #expect(g.storedAltitude(.pi / 2) > .pi / 2 - 1e-12)
        #expect(g.storedAzimuth(0) == -g.azimuthStep / 2 || abs(g.storedAzimuth(0) + g.azimuthStep / 2) < 1e-12)
    }

    /// Force as PencilKit keeps it, floor(f x 1000) / 1000 (step-2 builder's finding): a raw value just under a
    /// thousandth floors one step lower, and a kept value stays kept. Fails on the old rule (1e-6 added: 1.5).
    @Test func storedForceFloorsLikePencilKit() {
        let g = PencilGrain.self
        #expect(g.storedForce(1.4999999999999998) == 1.499)
        #expect(g.storedForce(1.5) == 1.5)
        #expect(g.storedForce(0.2329999999999) == 0.232)
        #expect(g.storedForce(-0.5) == 0 && g.storedForce(0) == 0)
        var rng = SystemRandomNumberGenerator()
        for i in 0..<20000 {
            var f = Double.random(in: 0...4.17, using: &rng)
            if i % 2 == 1 { f = (f * 1000).rounded() / 1000; if i % 4 == 1 { f = f.nextDown } }
            let s = g.storedForce(f)
            #expect(g.storedForce(s) == s)
            // f x 1000 can round up to a whole number, so PencilKit's floor may sit 1 ulp above f.
            #expect(s <= f + 1e-12 && f - s < 0.0021)
            if f * 1000 != (f * 1000).rounded() { #expect(s == floor(f * 1000) / 1000 || g.storedForce(floor(f * 1000) / 1000) == s) }
        }
    }

    /// UIKit's estimated-force update for a pencil sample after it was drawn: an update within
    /// the stroke's first `pencilEarlyWindow` s is taken (UIKit's first estimates are low), a later one keeps the
    /// force the frames drew with. Sample 0 is at 0 s, sample 13 at 54 ms.
    @Test func onlyAnEarlyLateForceIsTaken() {
        let width = PencilGrain.lineWidth(slot: 4)
        let ss = (0..<360).map { i in
            let u = Double(i) / 359
            return InkSample(x: 80 + 260 * u, y: 300 + 50 * sin(7 * u), t: Double(i) / 240, force: 0.3 + 3.5 * u * u,
                             altitude: 0.9, azimuth: 0.6)
        }
        for (index, takes) in [(0, true), (13, false)] {
            var b = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: .inkBlack, width: width))
            var est = [Int?](repeating: nil, count: 200)
            est[index] = 1
            b.add(Array(ss[0..<200]), estimationIndex: est)
            let before = b.raw[index].force
            b.update(estimationIndex: 1, force: 4.0, altitude: nil, azimuth: nil)
            #expect(before != 4.0)
            #expect((b.raw[index].force == 4.0) == takes)
            #expect((b.body[index].force == 4.0) == takes)
        }
    }
}
