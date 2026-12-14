import CoreGraphics
import Testing
@testable import NibEditing

/// The width slider's grown knob against fixed measured numbers (2x px / 2).
struct WidthPillTests {
    let c = CGPoint(x: 100, y: 200)

    @Test func restIsTheKnob() {
        let r = WidthPill.frame(knobCenter: c, progress: 0)
        #expect(r == CGRect(x: 86, y: 186, width: 28, height: 28))
        #expect(WidthPill.dotCenter(knobCenter: c, progress: 0) == c)
    }

    @Test func grownPillMatchesTheReference() {
        let p = WidthPill.frame(knobCenter: c)
        #expect(p.width == 52 && p.height == 88)
        #expect(p.midX == c.x)
        // Measured: the top 132 px (66 pt) above the track's centre line, the bottom 44 px (22 pt) under it.
        #expect(c.y - p.minY == 66)
        #expect(p.maxY - c.y == 22)
        // Rises 52 pt above the resting knob's top.
        #expect(WidthPill.frame(knobCenter: c, progress: 0).minY - p.minY == 52)
        #expect(WidthPill.cornerRadius == 26)
        // The dot's centre 50 px (25 pt) under the top: 41 pt above the track.
        let d = WidthPill.dotCenter(knobCenter: c)
        #expect(d.x == c.x && d.y - p.minY == 25 && c.y - d.y == 41)
    }

    @Test func halfwayStaysSeatedAndInside() {
        let h = WidthPill.frame(knobCenter: c, progress: 0.5)
        #expect(h.width == 40 && h.height == 58)
        #expect(h.maxY == c.y + 18)
        let d = WidthPill.dotCenter(knobCenter: c, progress: 0.5)
        #expect(h.contains(d))
        // Out-of-range progress is held at the ends.
        #expect(WidthPill.frame(knobCenter: c, progress: 2) == WidthPill.frame(knobCenter: c))
        #expect(WidthPill.frame(knobCenter: c, progress: -1) == WidthPill.frame(knobCenter: c, progress: 0))
    }

    @Test func dotFollowsTheWidth() {
        // Measured: 16 px at 0.8 mm, 28 px at 1.45 mm (within 1 pt).
        #expect(WidthPill.dotDiameter(millimetres: 0.8) == 8)
        #expect(abs(WidthPill.dotDiameter(millimetres: 1.45) - 14) <= 1)
        #expect(WidthPill.dotDiameter(millimetres: 0.05) == 1)
        #expect(WidthPill.dotDiameter(millimetres: 30) == WidthPill.maxDot)
        // The largest dot fits inside the pill's round top.
        #expect(WidthPill.maxDot / 2 <= WidthPill.dotBelowTop && WidthPill.maxDot <= WidthPill.width)
    }

    @Test func dotColourReadsOnWhite() {
        #expect(WidthPill.readsOnWhite(red: 0, green: 0, blue: 0))
        #expect(WidthPill.readsOnWhite(red: 0, green: 0.48, blue: 1))      // system blue
        #expect(WidthPill.readsOnWhite(red: 0.85, green: 0.1, blue: 0.1))  // red
        #expect(!WidthPill.readsOnWhite(red: 1, green: 1, blue: 1))
        #expect(!WidthPill.readsOnWhite(red: 1, green: 0.93, blue: 0.3))   // highlighter yellow
        #expect(!WidthPill.readsOnWhite(red: 0.7, green: 0.7, blue: 0.7))  // light grey
    }
}
