import Compression
import CoreGraphics
import Foundation
import Testing
@testable import NibInkFile
import NibStroke

/// LZFSE-decodes `count` bytes of `src` from `offset` into `dst`; the decoded length.
func compressionDecode(_ dst: UnsafeMutableRawBufferPointer, _ src: UnsafeRawBufferPointer, from offset: Int,
                       count: Int) -> Int {
    guard let d = dst.baseAddress, let s = src.baseAddress else { return 0 }
    return compression_decode_buffer(d.assumingMemoryBound(to: UInt8.self), dst.count,
                                     s.assumingMemoryBound(to: UInt8.self) + offset, count, nil, COMPRESSION_LZFSE)
}

@Suite struct PropertyTests {
    /// Random strokes of every kind: random tools, sizes, transforms, dashes, masks, shapes, extensions, wild values.
    @Test func seededRandomPages() throws {
        var rng = SeededRNG(40)
        for round in 0..<120 {
            var strokes: [NibInkFile.Stroke] = []
            let count = Int(rng.next() % 12)
            var date = Date(timeIntervalSinceReferenceDate: rng.range(-1e9, 2e9))
            for _ in 0..<count {
                let tool = EngineTool.allCases[Int(rng.next() % 5)]
                let n = rng.next() % 9 == 0 ? 1 + Int(rng.next() % 3) : 2 + Int(rng.next() % 400)
                let origin = CGPoint(x: rng.range(-2000, 2000), y: rng.range(-2000, 2000))
                var s = Fixture.stroke(tool, n: n, origin: origin, rng: &rng)
                s.color = InkColor(r: rng.unit(), g: rng.unit(), b: rng.unit(), a: rng.unit())
                if rng.next() % 3 == 0 {
                    s.transform = CGAffineTransform(a: rng.range(-2, 2), b: rng.range(-2, 2), c: rng.range(-2, 2),
                                                    d: rng.range(-2, 2), tx: rng.range(-500, 500), ty: rng.range(-500, 500))
                }
                if tool.rawValue <= 3, rng.next() % 4 == 0 {
                    s.dash = StrokeDash.Pattern(StrokeDash.allCases[Int(rng.next() % 3)], width: rng.range(0.1, 40))
                }
                if rng.next() % 4 == 0 {
                    let p = CGMutablePath()
                    p.addEllipse(in: CGRect(x: rng.range(-100, 100), y: rng.range(-100, 100), width: rng.range(1, 90),
                                            height: rng.range(1, 90)))
                    p.addRect(CGRect(x: rng.range(-100, 100), y: rng.range(-100, 100), width: 30, height: 20))
                    s.mask = InkMaskPath(p)
                }
                s.shape = rng.next() % 5 == 0
                if tool == .brushPen, rng.next() % 3 == 0 { s.nibRatio = 0.25 }
                var exts: [Data] = []
                if rng.next() % 6 == 0 {
                    exts = (0..<(1 + Int(rng.next() % 3))).map { _ in
                        Data((0..<Int(rng.next() % 40)).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
                    }
                }
                date = date.addingTimeInterval(rng.range(-100, 1000))
                strokes.append(NibInkFile.Stroke(stroke: s, createdAt: date, extensions: exts))
            }
            let data = NibInkFile.encode(strokes)
            let back = try NibInkFile.decode(data)
            #expect(back.count == strokes.count, "round \(round)")
            for (a, b) in zip(strokes, back) {
                #expect(expectSnapped(b.stroke, of: a.stroke) == [], "round \(round)")
                #expect(Fixture.ms(b.createdAt) == Fixture.ms(a.createdAt), "round \(round)")
                #expect(b.extensions == a.extensions)
            }
            #expect(NibInkFile.encode(back) == data, "round \(round)")
        }
    }

    /// Snapping is idempotent on every channel, so live snapped points re-encode unchanged.
    @Test func gridIsIdempotent() {
        var rng = SeededRNG(41)
        for _ in 0..<20_000 {
            let p = StrokePoint(x: rng.range(-5000, 5000), y: rng.range(-5000, 5000), t: rng.range(0, 600),
                                r: rng.range(0, 40), force: rng.range(0, 6), altitude: rng.range(0, .pi / 2),
                                azimuth: rng.range(-.pi, .pi))
            let s = InkGrid.snapped(p, tool: .pencil)
            #expect(InkGrid.snapped(s, tool: .pencil) == s)
        }
    }

    /// Timing evidence for the report (Debug numbers mean little; the bench measures Release).
    @Test func crcCostOnADensePage() {
        let data = NibInkFile.encode(Fixture.page(500, seed: 42))
        let clock = ContinuousClock()
        var crc: UInt32 = 0
        let d = clock.measure {
            for _ in 0..<20 { crc ^= data.withUnsafeBytes { CRC32C.checksum($0) } }
        }
        print("crc32c \(data.count) B x20: \(d)")
        #expect(crc == 0 || crc != 0)
    }
}
