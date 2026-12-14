import AppKit
import CoreGraphics
import Foundation
import NibStroke
import Testing
@testable import NibInk

@Suite(.serialized) @MainActor struct EngineInkTests {
    init() { _ = InkHost.ready }

    static let blue = NibStroke.InkColor(r: 0.1, g: 0.35, b: 0.9)

    /// Coverage-weighted width (pt) of a horizontal line in an RGBA premultiplied buffer: the mean over
    /// the middle third of the columns of the summed alpha in each column.
    func lineWidth(_ px: [UInt8], width w: Int, height h: Int, scale: CGFloat) -> Double {
        var total = 0.0
        let cols = (w / 3)..<(2 * w / 3)
        for x in cols {
            var sum = 0.0
            for y in 0..<h { sum += Double(px[(y * w + x) * 4 + 3]) / 255 }
            total += sum
        }
        return total / Double(cols.count) / Double(scale)
    }

    /// Engine strokes from the synthetic corpus, as the app's builder makes them.
    func corpusStrokes(color: NibStroke.InkColor = blue, width: Double = 0.6) -> [EngineStroke] {
        SyntheticInk.corpus.map { item in
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: color, width: width))
            b.add(item.samples)
            return b.finish()!
        }
    }

    func horizontal(width: Double, y: Double = 50, color: NibStroke.InkColor = .inkBlack) -> EngineStroke {
        let r = BallPen.radius(width: width)
        let pts = (0...100).map { i in StrokePoint(x: 20 + Double(i) * 2, y: y, t: Double(i) / 240, r: r, force: 1) }
        return EngineStroke(tool: .ballPen, color: color, width: width, points: pts)
    }

    // MARK: - Tag

    @Test func tagRoundTrip() {
        let seed = EngineInk.seed(for: .ballPen)
        #expect(seed == 0x4E1B_0101)
        #expect(EngineInk.tool(forSeed: seed) == .ballPen)
        for tool in EngineTool.allCases { #expect(EngineInk.tool(forSeed: EngineInk.seed(for: tool)) == tool) }
        #expect(EngineInk.tool(forSeed: 0x4E1B_0201) == nil)        // newer format version
        #expect(EngineInk.tool(forSeed: 0x4E1B_0100) == nil)        // unknown tool code
        #expect(EngineInk.tool(forSeed: 0x4E1C_0101) == nil)        // no mark
        #expect(EngineInk.tool(forSeed: 0) == nil)
        // PencilKit's own random seeds almost never carry the tag.
        var rng = SeededRandom(5)
        #expect((0..<100_000).allSatisfy { _ in EngineInk.tool(forSeed: UInt32.random(in: 0...UInt32.max, using: &rng)) == nil })
    }

    // MARK: - Existing NibInk operations keep the tag

    // MARK: - Width

    /// The vector export and the SDF raster both draw a ball pen line as wide as its width.
    @Test func vectorAndSDFWidthsMatchTheStyle() throws {
        let rect = CGRect(x: 0, y: 30, width: 240, height: 40)
        let scale: CGFloat = 8
        let w = Int(rect.width * scale), h = Int(rect.height * scale)
        for width in [0.3, 0.6, 1, 2, 4] {
            let e = horizontal(width: width)
            let vector = lineWidth(vectorRaster(try throughFile([e]), rect: rect, scale: scale), width: w, height: h, scale: scale)
            var bitmap = InkBitmap(width: w, height: h)
            SDFRasterizer.draw([e], into: &bitmap, origin: rect.origin, scale: Double(scale))
            var sdf = 0.0
            for x in (w / 3)..<(2 * w / 3) {
                sdf += InkMeasure.verticalSectionWidth(bitmap, x: x, rows: 0..<h, paper: 1, ink: e.color.luminance)
            }
            sdf /= Double(w / 3) * Double(scale)
            print(String(format: "ball pen %.1f pt: engine SDF %.3f, vector %.3f pt", width, sdf, vector))
            #expect(abs(vector - width) <= 0.05 * width)
            #expect(abs(sdf - width) <= 0.05 * width)
        }
    }

    // MARK: - Order and rendering

    @Test func vectorDrawsAOnePointStrokeAsARoundDot() throws {
        // A one-point engine stroke (a tap) is a round dot, also after the ink file.
        let dot = EngineStroke(tool: .ballPen, color: .inkBlack, width: 4, points: [StrokePoint(x: 50, y: 50, t: 0, r: 2)])
        let px = vectorRaster(try throughFile([dot]), rect: CGRect(x: 0, y: 0, width: 240, height: 100), scale: 2)
        let ink = stride(from: 3, to: px.count, by: 4).reduce(0.0) { $0 + Double(px[$1]) / 255 } / 4
        #expect(abs(ink - .pi * 4) < 0.5, "dot area \(ink) pt^2")
    }

    // MARK: - Performance

}

extension NibStroke.InkColor {
    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}
