import CoreGraphics
import Foundation
import Testing
import NibStroke
@testable import NibInk

/// Export and screen follow one rule (graphite caps against earlier graphite only and
/// greys pen ink). The screen's rule is the twin layer over the pen ink (`GraphiteRasterizer.Layer` with the pens as
/// its base; the GPU equals it within 2 levels); export is `EngineInk.drawVector` into a bitmap.
/// Cases that differed before: A, pen, B crossing export 208 vs screen 197; red pen under 12 strokes export R 64
/// vs screen R 255.
@Suite(.serialized) struct GraphiteScreenMatchExportTests {
    let w = PencilGrain.lineWidth(slot: 4)

    func line(_ a: CGPoint, _ b: CGPoint, tool: EngineTool = .pencil, color: NibStroke.InkColor = .inkBlack, force: Double = 3,
              width: Double? = nil, n: Int = 300) -> EngineStroke {
        let ww = width ?? w
        let pts = (0...n).map { i -> StrokePoint in
            let u = Double(i) / Double(n)
            return StrokePoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u, t: Double(i) / 240, r: ww / 2,
                               force: force, altitude: 1.1, azimuth: 0.7)
        }
        return EngineStroke(tool: tool, color: color, width: ww, points: pts)
    }

    static let W = 400, H = 320, k = 4.0

    func render(_ s: [EngineStroke]) -> [UInt8] {
        let W = Self.W, H = Self.H
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(H))
        ctx.scaleBy(x: CGFloat(Self.k), y: -CGFloat(Self.k))
        EngineInk.drawVector(s, in: ctx)
        let px = ctx.data!.bindMemory(to: UInt8.self, capacity: W * H * 4)
        return Array(UnsafeBufferPointer(start: px, count: W * H * 4))
    }

    /// The screen's rule: the page's pen ink (export's own raster of the pens) as the layer's base, then every
    /// graphite stroke in order. Valid for these scenes, where no pen stroke lies over graphite.
    func screen(_ s: [EngineStroke]) -> [UInt8] {
        let pens = render(s.filter { $0.tool != .pencil })
        let n = Self.W * Self.H
        var base = [Double](repeating: 0, count: n), rgb = [Double](repeating: 0, count: n * 3)
        for i in 0..<n {
            base[i] = Double(pens[i * 4 + 3]) / 255
            for c in 0..<3 { rgb[i * 3 + c] = Double(pens[i * 4 + c]) / 255 }
        }
        var layer = GraphiteRasterizer.Layer(width: Self.W, height: Self.H, base: base, baseRGB: rgb)
        layer.draw(s.filter { $0.tool == .pencil }.map { (GraphiteEntry(stroke: $0).stamps, $0.color) }, origin: .zero, scale: Self.k)
        var out = [UInt8](repeating: 0, count: n * 4)
        for i in 0..<n {
            for c in 0..<3 { out[i * 4 + c] = UInt8(min(max(layer.rgb[i * 3 + c] * 255, 0), 255).rounded()) }
            out[i * 4 + 3] = UInt8(min(max(layer.alpha[i] * 255, 0), 255).rounded())
        }
        return out
    }

    func worst(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) } }

    @Test func exportFollowsTheScreenRule() {
        let k = Self.k, W = Self.W
        // Pencil A, a blue pen stroke elsewhere, pencil B crossing A.
        let A = line(CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 60))
        let B = line(CGPoint(x: 20, y: 60), CGPoint(x: 80, y: 20))
        let pen = line(CGPoint(x: 5, y: 75), CGPoint(x: 95, y: 75), tool: .ballPen, color: NibStroke.InkColor(r: 0, g: 0, b: 1), force: 0, width: 1)
        let e1 = render([A, pen, B]), s1 = render([A, B]), sc1 = screen([A, pen, B])
        func maxA(_ p: [UInt8]) -> Int {
            var m = 0
            for y in Int(35 * k)..<Int(45 * k) { for x in Int(45 * k)..<Int(55 * k) { m = max(m, Int(p[(y * W + x) * 4 + 3])) } }
            return m
        }
        print("[graphite G2] crossing max alpha: export A,pen,B \(maxA(e1)); export A,B \(maxA(s1)); screen rule \(maxA(sc1)) (cap 224); export vs screen worst \(worst(e1, sc1))")
        #expect(maxA(e1) == maxA(s1))
        #expect(maxA(e1) <= 225)
        #expect(worst(e1, sc1) <= 2)

        // Opaque red pen under 12 graphite strokes.
        let red = line(CGPoint(x: 10, y: 40), CGPoint(x: 90, y: 40), tool: .ballPen, color: NibStroke.InkColor(r: 1, g: 0, b: 0), force: 0, width: 3)
        var shade: [EngineStroke] = []
        for i in 0..<12 { let x = 30 + Double(i) * 0.6; shade.append(line(CGPoint(x: x, y: 30), CGPoint(x: x, y: 50))) }
        let e2 = render([red] + shade), sc2 = screen([red] + shade), only = render([red])
        var minE = 255, minS = 255
        for y in Int(39 * k)..<Int(41 * k) {
            for x in Int(31 * k)..<Int(36 * k) {
                let i = (y * W + x) * 4
                guard only[i + 3] == 255 else { continue }
                minE = min(minE, Int(e2[i])); minS = min(minS, Int(sc2[i]))
            }
        }
        print("[graphite G2] red pen under graphite: export R down to \(minE), screen rule \(minS); export vs screen worst \(worst(e2, sc2))")
        #expect(minS < 160)
        #expect(abs(minE - minS) <= 2)
        #expect(worst(e2, sc2) <= 2)
    }
}
