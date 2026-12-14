import Foundation
import CoreGraphics
import Testing
import NibStroke

// Every slider the pen popover shows for the fountain and brush pens changes
// what Nib Ink draws, and at the defaults the ink is exactly what it was.

private let page = TunedPens.pageUnits

/// A 240 Hz S stroke with a pressure swell (Pencil), or force 0 (finger).
private func stroke(finger: Bool = false) -> [InkSample] {
    let n = 240
    return (0...n).map { i in
        let u = Double(i) / Double(n)
        return InkSample(x: 100 + 300 * u, y: 300 + 60 * sin(2 * .pi * u), t: Double(i) / 240,
                         force: finger ? 0 : 0.3 + 0.9 * sin(u * .pi))
    }
}

private func points(_ pen: PressurePen, feel: InkFeel?, finger: Bool = false) -> [StrokePoint] {
    let style = StrokeStyle(tool: pen == .fountain ? .fountainPen : .brushPen, color: .inkBlack, width: 4.68, feel: feel)
    let tuning: StrokeBuilder.FilterTuning = pen == .fountain ? .tunedFountainPen(pageWidth: page)
        : .tunedBrushPen(pageWidth: page)
    var b = StrokeBuilder(style: style, tuning: tuning)
    for s in stroke(finger: finger) { b.add([s]) }
    return b.finish()?.points ?? []
}

private func nibRatio(_ pen: PressurePen, feel: InkFeel?) -> Double {
    let style = StrokeStyle(tool: pen == .fountain ? .fountainPen : .brushPen, color: .inkBlack, width: 4.68, feel: feel)
    var b = StrokeBuilder(style: style, tuning: pen == .fountain ? .tunedFountainPen(pageWidth: page)
                                                                 : .tunedBrushPen(pageWidth: page))
    for s in stroke() { b.add([s]) }
    return b.finish()?.nibRatio ?? 1
}

/// Largest difference in radius (or position) between two strokes of the same samples.
private func difference(_ a: [StrokePoint], _ b: [StrokePoint]) -> Double {
    guard a.count == b.count else { return .infinity }
    return zip(a, b).map { max(abs($0.r - $1.r), hypot($0.x - $1.x, $0.y - $1.y)) }.max() ?? 0
}

@Suite struct PenSliderInkTests {
    /// The defaults (50% sharpness and pressure; the fountain's 33% flatness, the brush's Round) draw exactly
    /// what the engine drew before the sliders were wired: the fountain as with flatness alone, the brush as
    /// with no feel at all.
    @Test func defaultsDrawTheSameInk() {
        let fountainBefore = points(.fountain, feel: InkFeel(tipFlatness: 1.0 / 3))
        let fountainNow = points(.fountain, feel: InkFeel(tipSharpness: 0.5, pressureSensitivity: 0.5, tipFlatness: 1.0 / 3))
        #expect(!fountainBefore.isEmpty && fountainBefore == fountainNow)
        for finger in [false, true] {
            let brushBefore = points(.brush, feel: nil, finger: finger)
            let brushNow = points(.brush, feel: InkFeel(tipSharpness: 0.5, pressureSensitivity: 0.5, tipFlatness: 0), finger: finger)
            #expect(!brushBefore.isEmpty && brushBefore == brushNow, "finger \(finger)")
        }
    }

    /// Each slider, moved from its default, changes the fountain's and the brush's ink.
    @Test(arguments: [PressurePen.fountain, .brush])
    func everySliderChangesTheInk(_ pen: PressurePen) {
        let flat = pen == .fountain ? 1.0 / 3 : 0
        let base = points(pen, feel: InkFeel(tipFlatness: flat))
        for (name, feel) in [("Tip Sharpness 0", InkFeel(tipSharpness: 0, tipFlatness: flat)),
                             ("Tip Sharpness 100", InkFeel(tipSharpness: 1, tipFlatness: flat)),
                             ("Pressure Sensitivity 0", InkFeel(pressureSensitivity: 0, tipFlatness: flat)),
                             ("Pressure Sensitivity 100", InkFeel(pressureSensitivity: 1, tipFlatness: flat))] {
            let d = difference(base, points(pen, feel: feel))
            print("item5 \(pen) \(name): largest change \(d)")
            #expect(d > 0.2, "\(pen) \(name) did not change the ink (\(d))")
        }
        // Tip Flatness: the nib's axis ratio follows it on both pens.
        #expect(nibRatio(pen, feel: InkFeel(tipFlatness: 1)) < nibRatio(pen, feel: InkFeel(tipFlatness: flat)) - 0.2)
        // A finger has no force (#37 review): Pressure Sensitivity changes nothing, where it would be a hidden
        // thickness knob; Tip Sharpness still shapes the ends.
        let fingerBase = points(pen, feel: InkFeel(tipFlatness: flat), finger: true)
        for s in [0.0, 1.0] {
            let d = difference(fingerBase, points(pen, feel: InkFeel(pressureSensitivity: s, tipFlatness: flat), finger: true))
            print("item5 \(pen) finger Pressure Sensitivity \(s): largest change \(d)")
            #expect(d == 0, "\(pen): a finger stroke changed with Pressure Sensitivity \(s) (\(d))")
        }
        let sharp = difference(fingerBase, points(pen, feel: InkFeel(tipSharpness: 1, tipFlatness: flat), finger: true))
        #expect(sharp > 0.2, "\(pen): a finger stroke did not change with Tip Sharpness (\(sharp))")
    }

    /// The direction of each: sharper ends are thinner, more pressure sensitivity swings the width more.
    @Test func slidersGoTheRightWay() {
        func ends(_ f: InkFeel) -> Double { let p = points(.fountain, feel: f); return p.first!.r + p.last!.r }
        #expect(ends(InkFeel(tipSharpness: 1)) < ends(InkFeel(tipSharpness: 0.5)))
        #expect(ends(InkFeel(tipSharpness: 0.5)) < ends(InkFeel(tipSharpness: 0)))
        func swing(_ f: InkFeel) -> Double {
            let r = points(.brush, feel: f).dropFirst(40).dropLast(40).map(\.r)
            return (r.max() ?? 0) - (r.min() ?? 0)
        }
        #expect(swing(InkFeel(pressureSensitivity: 1, tipFlatness: 0)) > swing(InkFeel(tipFlatness: 0)))
        #expect(swing(InkFeel(pressureSensitivity: 0, tipFlatness: 0)) < swing(InkFeel(tipFlatness: 0)) / 2)
    }
}
