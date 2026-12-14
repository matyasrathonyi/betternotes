import CoreGraphics
import Foundation
import Testing
import NibStroke
@testable import NibInk

/// Thumbnails and export of the graphite pencil: consecutive pencil strokes are
/// one image from the CPU twin, so two crossing strokes keep the 0.88 ceiling, and a thumbnail shows exactly the
/// twin's pixels. Graphite only: there is no look to set; an older default look drew
/// particles in export. No PencilKit: the stored form is the page's `.nibink`.
@Suite struct GraphiteExportTests {
    func strokes() -> [EngineStroke] {
        let w = PencilGrain.lineWidth(slot: 4)
        func line(_ a: CGPoint, _ b: CGPoint) -> EngineStroke {
            let pts = (0...300).map { i -> StrokePoint in
                let u = Double(i) / 300
                return StrokePoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u, t: Double(i) / 240, r: w / 2,
                                   force: 3, altitude: 1.1, azimuth: 0.7)
            }
            return EngineStroke(tool: .pencil, color: .inkBlack, width: w, points: pts)
        }
        return [line(CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 60)), line(CGPoint(x: 20, y: 60), CGPoint(x: 80, y: 20))]
    }

    @Test func graphiteThumbnailEqualsTheTwinAndKeepsTheCeiling() {
        let s = strokes()
        let k = 4.0, W = 100 * 4, H = 80 * 4
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Page space, y down, k pixels per point.
        ctx.translateBy(x: 0, y: CGFloat(H))
        ctx.scaleBy(x: CGFloat(k), y: -CGFloat(k))
        EngineInk.drawVector(s, in: ctx)
        let px = ctx.data!.bindMemory(to: UInt8.self, capacity: W * H * 4)
        let twin = GraphiteImage.rgba(s.map { (GraphiteEntry(stroke: $0).stamps, $0.color) }, width: W, height: H,
                                      origin: .zero, scale: k)
        var worst = 0, over2 = 0, inked = 0, maxA = 0
        for i in 0..<(W * H) {
            let a = Int(px[i * 4 + 3]), b = Int(twin[i * 4 + 3])
            if a > 0 || b > 0 { inked += 1 }
            worst = max(worst, abs(a - b))
            if abs(a - b) > 2 { over2 += 1 }
            maxA = max(maxA, a)
        }
        print("[graphite export] thumbnail vs twin: \(inked) ink pixels, worst \(worst), \(over2) over 2, max alpha \(maxA)/255")
        #expect(inked > 1000)
        #expect(over2 == 0)
        #expect(maxA <= 225)
    }

    /// Graphite only: a pencil stroke read back from a file (as every stroke drawn with the particle look is, since
    /// the look was never stored) exports and thumbnails as graphite, pixel for pixel the twin's. The file is the
    /// page's `.nibink`; the export is Nib's vector renderer.
    @Test func aStoredPencilStrokeExportsAsGraphite() throws {
        let back = try throughFile(strokes())
        #expect(back.count == 2 && back.allSatisfy { $0.tool == .pencil })
        let k = 4.0, W = 100 * 4, H = 80 * 4
        let exported = vectorRaster(back, rect: CGRect(x: 0, y: 0, width: 100, height: 80), scale: CGFloat(k))
        let twin = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        twin.translateBy(x: 0, y: CGFloat(H))
        twin.scaleBy(x: CGFloat(k), y: -CGFloat(k))
        var canvas: GraphiteCanvas?
        EngineInk.drawGraphite(back, in: twin, canvas: &canvas)
        let b = twin.data!.bindMemory(to: UInt8.self, capacity: W * H * 4)
        var differ = 0, inked = 0
        for i in 0..<(W * H) {
            if b[i * 4 + 3] > 0 { inked += 1 }
            if (0..<4).contains(where: { exported[i * 4 + $0] != b[i * 4 + $0] }) { differ += 1 }
        }
        print("[graphite export] stored pencil strokes: \(inked) inked px, \(differ) differ from the graphite twin")
        #expect(inked > 1000)
        #expect(differ == 0)
    }
}
