import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

/// Highlighter gates on the CPU twin, against measured pixel values.
@Suite struct HighlighterTests {
    let page = 834.24  // page points = page units, so widths read in units directly
    var radius: Double { HighlighterInk.width(pageWidth: page) / 2 }

    func stroke(_ xy: [(Double, Double)], color: InkColor = HighlighterInk.yellow) -> EngineStroke {
        EngineStroke(tool: .ballPen, color: color, width: 2 * radius,
                     points: xy.enumerated().map { StrokePoint(x: $1.0, y: $1.1, t: Double($0), r: radius) })
    }

    func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, n: Int = 40) -> [(Double, Double)] {
        (0...n).map { i in let t = Double(i) / Double(n); return (x0 + (x1 - x0) * t, y0 + (y1 - y0) * t) }
    }

    func over(_ rgb: (UInt8, UInt8, UInt8), _ f: InkBitmap, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        let p = f.pixel(x, y)
        func m(_ a: UInt8, _ b: UInt8) -> Int { Int((Double(a) * Double(b) / 255).rounded()) }
        return (m(rgb.0, p.r), m(rgb.1, p.g), m(rgb.2, p.b))
    }

    func close(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tol: Int = 3) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol
    }

    @Test func multiplyFitsTheReferencePixels() {
        let s = stroke(line(20, 40, 120, 40))
        let f = HighlightRasterizer.factorImage([s], width: 160, height: 80, origin: .zero, scale: 1)
        // Interior pixel over the measured backdrops.
        let white = over((255, 255, 255), f, 70, 40)
        let paper = over((249, 247, 233), f, 70, 40)
        let grid = over((218, 218, 216), f, 70, 40)
        print("[highlighter] white \(white) paper \(paper) grid \(grid)")
        #expect(close(white, (254, 255, 155)))
        #expect(close(paper, (247, 247, 141)))
        #expect(close(grid, (219, 219, 131)))
        // Plain alpha cannot do this: the paper pixel needs alpha 0.10 in red and 0.41 in blue.
    }

    @Test func twoStrokesMultiplyOneStrokeDoesNotDarkenItself() {
        // Crossing: (255, 255, 94) where two touch, 155 alone; ratio 0.606.
        let a = stroke(line(10, 50, 150, 50))
        let b = stroke(line(80, 10, 80, 150))
        let f = HighlightRasterizer.factorImage([a, b], width: 160, height: 160, origin: .zero, scale: 1)
        let single = Double(over((255, 255, 255), f, 30, 50).2)
        let cross = Double(over((255, 255, 255), f, 80, 50).2)
        print("[highlighter] single \(single) crossing \(cross)")
        #expect(abs(cross - 94) <= 3)
        #expect(abs(cross / single - 94.0 / 155.0) <= 0.05 * 94.0 / 155.0)

        // One stroke over itself: a small circle (r 5 units, width 24: every pixel is covered many times by
        // pieces that are not neighbours) and a back-and-forth stroke stay one colour inside.
        let ring = stroke((0...60).map { i in let t = Double(i) / 60 * 2 * .pi; return (60 + 5 * cos(t), 60 + 5 * sin(t)) })
        let back = stroke(line(20, 120, 140, 120, n: 30) + line(140, 121, 20, 122, n: 30))
        let g = HighlightRasterizer.factorImage([ring, back], width: 160, height: 160, origin: .zero, scale: 1)
        var inside = Set<UInt8>()
        for y in 55...65 { for x in 50...70 { inside.insert(g.pixel(x, y).b) } }
        for y in 116...126 { for x in 30...130 { inside.insert(g.pixel(x, y).b) } }
        #expect(inside == [155], "\(inside.sorted())")
    }

    @Test func constantWidthAndRoundEnds() {
        let s = stroke(line(30, 40.3, 130, 40.3))
        let scale = 4.0
        let f = HighlightRasterizer.factorImage([s], width: 640, height: 320, origin: .zero, scale: scale)
        // Width from the blue channel's coverage, in units (gate: within 0.3 units of 24).
        let ink = 155.0 / 255
        var widths: [Double] = []
        for x in stride(from: 160, to: 480, by: 7) {
            let cov = (0..<320).map { y in (1 - Double(f.pixel(x, y).b) / 255) / (1 - ink) }
            widths.append(cov.reduce(0, +) / scale)
        }
        let lo = widths.min()!, hi = widths.max()!
        print("[highlighter] width \(lo) to \(hi) units")
        #expect(abs(lo - 24) <= 0.3 && abs(hi - 24) <= 0.3)
        // Round end: the cap reaches r past the end point on the axis and r x sin(60) at half height.
        func reach(_ y: Double) -> Double {
            let row = Int(y * scale)
            var last = 0
            for x in 0..<640 where f.pixel(x, row).b < 220 { last = x }
            return Double(last + 1) / scale - 130
        }
        #expect(abs(reach(40.3) - 12) <= 0.5)
        #expect(abs(reach(40.3 + 6) - 12 * sin(.pi / 3)) <= 0.5)
    }

    @Test func slotsAndSwatchesAreTheDefaults() {
        let mm = SlotWidths.millimetresPerUnit
        let w = [10.0, 18, 28].map { HighlighterInk.widthUnits(slot: $0) }
        #expect(w == [12, 24, 36])
        #expect(zip(w.map { $0 * mm }, [2.3, 4.6, 6.9]).allSatisfy { abs($0 - $1) < 0.05 })  // the UI shows mm rounded to 0.1
        // 612 pt page: 24 units = 17.61 pt.
        #expect(abs(HighlighterInk.lineWidth(slot: 18) - 24 * 612 / 834.24) < 1e-9)
        // Between and beyond the slots: linear, never zero.
        #expect(HighlighterInk.widthUnits(slot: 14) == 18)
        #expect(HighlighterInk.widthUnits(slot: 1) > 0)
        for c in [HighlighterInk.yellow, HighlighterInk.green, HighlighterInk.blue] { #expect(c.a == 0.5) }
    }
}
