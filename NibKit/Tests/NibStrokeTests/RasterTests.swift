import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

@Suite struct SDFRasterizerTests {
    func stroke(_ xy: [(Double, Double)], r: Double, color: InkColor = InkColor(r: 0, g: 0, b: 0)) -> EngineStroke {
        EngineStroke(tool: .ballPen, color: color, width: 2 * r,
                     points: xy.enumerated().map { StrokePoint(x: $1.0, y: $1.1, t: Double($0), r: r) })
    }

    @Test func coverageIsARampCentredOnTheEdge() {
        // Stage 1's one-pixel ramp.
        #expect(SDFRasterizer.coverage(signedDistance: 0, pixel: 0.5, ramp: 1) == 0.5)
        #expect(SDFRasterizer.coverage(signedDistance: -0.25, pixel: 0.5, ramp: 1) == 1)
        #expect(SDFRasterizer.coverage(signedDistance: 0.25, pixel: 0.5, ramp: 1) == 0)
        #expect(abs(SDFRasterizer.coverage(signedDistance: 0.1, pixel: 0.5, ramp: 1) - 0.3) < 1e-12)
        // Default: a smoothstep 2.3 pixels wide, PencilKit's fitted edge.
        #expect(InkEdge.rampPixels == 2.3)
        #expect(SDFRasterizer.coverage(signedDistance: 0, pixel: 0.5) == 0.5)
        #expect(SDFRasterizer.coverage(signedDistance: -0.575, pixel: 0.5) == 1)
        #expect(SDFRasterizer.coverage(signedDistance: 0.575, pixel: 0.5) == 0)
        let u = 0.5 - 1 / 2.3
        #expect(abs(SDFRasterizer.coverage(signedDistance: 0.5, pixel: 0.5) - u * u * (3 - 2 * u)) < 1e-12)
        // Symmetric about the edge, so the coverage width is unchanged.
        #expect(abs(SDFRasterizer.coverage(signedDistance: 0.3, pixel: 0.5) + SDFRasterizer.coverage(signedDistance: -0.3, pixel: 0.5) - 1) < 1e-12)
    }

    @Test func lineWidthAndEdgeRamp() {
        let scale = 4.0
        for r in [0.3, 1, 2.5] {
            let s = stroke((0...40).map { (10 + Double($0) * 2, 20.13) }, r: r)
            var b = InkBitmap(width: 400, height: 160)
            SDFRasterizer.draw([s], into: &b, origin: .zero, scale: scale)
            let widths = InkMeasure.profile(b, columns: 100..<300, rows: 0..<160, paper: 1, ink: 0)
            let sum = InkMeasure.summary(widths)
            #expect(abs(sum.mean / scale - 2 * r) < 0.01, "r \(r): \(sum)")
            #expect(sum.max - sum.min < 0.02)
            if r >= 1 {
                let column = (0..<160).map { InkMeasure.coverage(b.luminance(200, $0), paper: 1, ink: 0) }
                // The default smoothstep 2.3 px wide measures 1.40 px from 10% to 90% continuously; sampled
                // at pixel centres and linear between samples, 1.2 to 2.2 px depending on where the edge
                // falls inside a pixel. (Stage 1's one-pixel ramp: 0.8 to 1.6.)
                let ramp = InkMeasure.edgeRamp(Array(column.prefix(81)))!
                print("[raster] r \(r) ramp \(ramp) px")
                #expect(ramp >= 1.2 - 1e-9 && ramp <= 2.2 + 1e-9, "ramp \(ramp) px")
            }
        }
    }

    @Test func joinsAreBlendedOnceWithinAStroke() {
        // A half-transparent circle drawn from many short pieces: the centre line has one colour all round.
        let pts = (0...160).map { i -> (Double, Double) in
            let a = Double(i) / 160 * 1.9 * .pi
            return (50 + 30 * cos(a), 50 + 30 * sin(a))
        }
        let s = stroke(pts, r: 2, color: InkColor(r: 0, g: 0, b: 0, a: 0.5))
        var b = InkBitmap(width: 400, height: 400)
        SDFRasterizer.draw([s], into: &b, origin: .zero, scale: 4)
        var values = Set<UInt8>()
        for i in 0..<150 {
            let a = Double(i) / 150 * 1.85 * .pi
            let x = Int((50 + 30 * cos(a)) * 4), y = Int((50 + 30 * sin(a)) * 4)
            values.insert(b.pixel(x, y).r)
        }
        // 255 * (1 - 0.5) = 127.5, so 127 or 128 everywhere and nothing darker at the joins.
        #expect(values.isSubset(of: [127, 128]), "\(values.sorted())")
    }

    @Test func aDotIsRoundWithTheRightArea() {
        let s = stroke([(20, 20)], r: 3)
        var b = InkBitmap(width: 160, height: 160)
        SDFRasterizer.draw([s], into: &b, origin: .zero, scale: 4)
        var area = 0.0
        for y in 0..<160 { for x in 0..<160 { area += InkMeasure.coverage(b.luminance(x, y), paper: 1, ink: 0) } }
        #expect(abs(area / 16 - .pi * 9) < 0.1, "area \(area / 16)")
    }

    @Test func strokesBlendInOrderInSRGB() {
        let red = stroke([(0, 10), (40, 10)], r: 3, color: InkColor(r: 1, g: 0, b: 0))
        let blue = stroke([(20, 0), (20, 40)], r: 3, color: InkColor(r: 0, g: 0, b: 1, a: 0.5))
        var b = InkBitmap(width: 160, height: 160)
        SDFRasterizer.draw([red, blue], into: &b, origin: .zero, scale: 4)
        let p = b.pixel(80, 40)
        #expect(abs(Int(p.r) - 128) <= 1 && p.g == 0 && abs(Int(p.b) - 128) <= 1, "\(p)")
    }
}
