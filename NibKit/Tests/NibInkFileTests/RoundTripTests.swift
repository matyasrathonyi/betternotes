import CoreGraphics
import Foundation
import Testing
@testable import NibInkFile
import NibStroke

@Suite struct RoundTripTests {
    func roundTrip(_ strokes: [NibInkFile.Stroke], sourceLocation: SourceLocation = #_sourceLocation) throws
        -> [NibInkFile.Stroke] {
        let data = NibInkFile.encode(strokes)
        let back = try NibInkFile.decode(data)
        let kept = strokes.filter { !$0.stroke.points.isEmpty }
        #expect(back.count == kept.count, sourceLocation: sourceLocation)
        for (a, b) in zip(kept, back) {
            #expect(expectSnapped(b.stroke, of: a.stroke) == [], sourceLocation: sourceLocation)
            #expect(Fixture.ms(b.createdAt) == Fixture.ms(a.createdAt), sourceLocation: sourceLocation)
            #expect(b.extensions == a.extensions, sourceLocation: sourceLocation)
        }
        // Quantise once: the decoded page encodes to the same bytes.
        #expect(NibInkFile.encode(back) == data, sourceLocation: sourceLocation)
        return back
    }

    @Test func emptyPageIsASmallValidFile() throws {
        let data = NibInkFile.encode([])
        #expect(NibInkFile.isNibInk(data))
        #expect(data.count == Layout.minimumFile)
        #expect(try NibInkFile.decode(data).isEmpty)
        let h = try NibInkFile.header(data)
        #expect(h.strokeCount == 0 && h.bodyLength == 0 && h.storedLength == 0 && h.bounds.isEmpty)
        #expect(h.formatVersion == 1 && h.minReaderVersion == 1)
    }

    @Test(arguments: EngineTool.allCases) func everyTool(_ tool: EngineTool) throws {
        var rng = SeededRNG(UInt64(tool.rawValue) * 977)
        let strokes = (0..<6).map { i in
            NibInkFile.Stroke(stroke: Fixture.stroke(tool, n: 20 + 37 * i, rng: &rng),
                              createdAt: Fixture.epoch.addingTimeInterval(Double(i) * 1.7))
        }
        let back = try roundTrip(strokes)
        for b in back {
            let p = b.stroke.points[3]
            switch tool {
            case .pencil:
                #expect(p.force > 0 && p.altitude != InkGrid.defaultAltitude && p.azimuth != 0)
            case .fountainPen:
                #expect(p.force == 0 && p.altitude == .pi / 2 && p.azimuth != 0)
                #expect(b.stroke.nibRatio < 1)
            case .ballPen, .brushPen, .highlighter:
                #expect(p.force == 0 && p.altitude == .pi / 2 && p.azimuth == 0)
            }
        }
    }

    @Test func fountainNibRatioAndAngle() throws {
        var rng = SeededRNG(5)
        var s = Fixture.stroke(.fountainPen, n: 80, rng: &rng)
        s.nibRatio = 0.25
        var pts = s.points
        for i in pts.indices { pts[i].azimuth = -0.7 + 0.01 * Double(i) }   // a turning nib
        s.points = pts
        let back = try roundTrip([NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)])
        #expect(back[0].stroke.nibRatio == InkGrid.snappedNibRatio(0.25))
        #expect(back[0].stroke.points.map(\.azimuth) == pts.map { InkGrid.snappedAzimuth($0.azimuth) })
        // A round nib (ratio 1) stores no ratio and reads 1.
        var round = s
        round.nibRatio = 1
        let data = NibInkFile.encode([NibInkFile.Stroke(stroke: round, createdAt: Fixture.epoch)])
        #expect(try NibInkFile.decode(data)[0].stroke.nibRatio == 1)
    }

    @Test func azimuthWrapsAcrossPi() throws {
        var rng = SeededRNG(6)
        var s = Fixture.stroke(.pencil, n: 50, rng: &rng)
        var pts = s.points
        for i in pts.indices { pts[i].azimuth = (i % 2 == 0 ? 3.14 : -3.14) }
        s.points = pts
        _ = try roundTrip([NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)])
    }

    @Test(arguments: StrokeDash.allCases) func dashedPens(_ kind: StrokeDash) throws {
        var rng = SeededRNG(7)
        var strokes: [NibInkFile.Stroke] = []
        for tool in [EngineTool.ballPen, .fountainPen, .brushPen] {
            var s = Fixture.stroke(tool, n: 70, rng: &rng)
            s.dash = StrokeDash.Pattern(kind, width: 1.8)
            strokes.append(NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch))
            // Resized: the scale goes into the stored pattern.
            s.transform = CGAffineTransform(scaleX: 2.5, y: 2.5)
            strokes.append(NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch))
        }
        let back = try roundTrip(strokes)
        #expect(back[0].stroke.dash == StrokeDash.Pattern(kind, width: 1.8))
        #expect(back[1].stroke.dash == StrokeDash.Pattern(kind, width: StrokeDash.Pattern(kind, width: 1.8).unit * 2.5))
    }

    @Test func maskedStrokes() throws {
        var rng = SeededRNG(8)
        var strokes: [NibInkFile.Stroke] = []
        for tool in EngineTool.allCases {
            let s = Fixture.stroke(tool, n: 90, rng: &rng)
            let b = s.bounds
            let e = StrokeErasing.Eraser(points: [CGPoint(x: b.midX, y: b.minY - 3), CGPoint(x: b.midX + 1, y: b.maxY + 3)],
                                         radius: 1.5)
            let masked = try #require(StrokeErasing.mask(s, eraser: e)?.first)
            #expect(masked.mask != nil)
            strokes.append(NibInkFile.Stroke(stroke: masked, createdAt: Fixture.epoch))
            // Moved and rotated: the mask goes to page space with the points.
            var moved = masked
            moved.transform = CGAffineTransform(rotationAngle: 0.3).translatedBy(x: 12.345, y: -7.5)
            strokes.append(NibInkFile.Stroke(stroke: moved, createdAt: Fixture.epoch))
        }
        _ = try roundTrip(strokes)
    }

    @Test func maskWithEveryOpKind() throws {
        var rng = SeededRNG(9)
        var s = Fixture.stroke(.ballPen, n: 30, rng: &rng)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -10.004, y: 3.3))
        p.addLine(to: CGPoint(x: 400.126, y: 3.3))
        p.addQuadCurve(to: CGPoint(x: 400, y: 300), control: CGPoint(x: 500, y: 150.5))
        p.addCurve(to: CGPoint(x: -10, y: 300), control1: CGPoint(x: 300, y: 400), control2: CGPoint(x: 100, y: 350))
        p.closeSubpath()
        p.move(to: CGPoint(x: 50, y: 50))
        p.addLine(to: CGPoint(x: 60, y: 50))
        p.addLine(to: CGPoint(x: 60, y: 60))
        p.closeSubpath()
        s.mask = InkMaskPath(p)
        _ = try roundTrip([NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)])
    }

    /// An empty mask is written as it is and reads back as an empty mask (the stroke shows nowhere); it never turns
    /// into "no mask" (the whole stroke shown again).
    @Test func emptyMaskStaysEmpty() throws {
        var rng = SeededRNG(10)
        var s = Fixture.stroke(.brushPen, n: 30, rng: &rng)
        s.mask = InkMaskPath(CGMutablePath())
        let back = try roundTrip([NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)])
        let mask = try #require(back[0].stroke.mask)
        #expect(mask.path.isEmpty)
    }

    @Test func shapeFlag() throws {
        var rng = SeededRNG(11)
        var s = Fixture.stroke(.ballPen, n: 5, rng: &rng)
        s.shape = true
        var h = Fixture.stroke(.highlighter, n: 5, rng: &rng)
        h.shape = false
        let back = try roundTrip([s, h].map { NibInkFile.Stroke(stroke: $0, createdAt: Fixture.epoch) })
        #expect(back[0].stroke.shape && !back[1].stroke.shape)
    }

    @Test func transformsAreBakedIn() throws {
        var rng = SeededRNG(12)
        let base = Fixture.stroke(.fountainPen, n: 50, rng: &rng)
        let transforms: [CGAffineTransform] = [
            CGAffineTransform(translationX: 13.37, y: -4.2),
            CGAffineTransform(rotationAngle: 1.1),
            CGAffineTransform(scaleX: 0.6, y: 0.6),
            CGAffineTransform(a: 1.3, b: 0.2, c: -0.4, d: 0.9, tx: 100, ty: 20),
            CGAffineTransform(scaleX: -1, y: 1),
        ]
        let strokes = transforms.map { t -> NibInkFile.Stroke in
            var s = base
            s.transform = t
            return NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)
        }
        let back = try roundTrip(strokes)
        for b in back { #expect(b.stroke.transform == .identity) }
    }

    @Test func singlePointAndTwoPointStrokes() throws {
        let one = EngineStroke(tool: .ballPen, color: .inkBlack, width: 1,
                               points: [StrokePoint(x: 10.004, y: 20.006, t: 0, r: 0.5)])
        let two = EngineStroke(tool: .pencil, color: .inkBlack, width: 1, points: [
            StrokePoint(x: 10, y: 20, t: 0, r: 0.5, force: 0.3), StrokePoint(x: 11, y: 21, t: 0.01, r: 0.6, force: 0.4),
        ])
        let back = try roundTrip([one, two].map { NibInkFile.Stroke(stroke: $0, createdAt: Fixture.epoch) })
        #expect(back[0].stroke.points.count == 1 && back[1].stroke.points.count == 2)
    }

    /// A stroke without points is not written.
    @Test func strokeWithoutPointsIsDropped() throws {
        var rng = SeededRNG(13)
        let empty = EngineStroke(tool: .ballPen, color: .inkBlack, width: 1, points: [])
        let real = Fixture.stroke(.ballPen, n: 10, rng: &rng)
        let back = try roundTrip([empty, real, empty].map { NibInkFile.Stroke(stroke: $0, createdAt: Fixture.epoch) })
        #expect(back.count == 1)
    }

    @Test func veryLongStroke() throws {
        var rng = SeededRNG(14)
        let s = Fixture.stroke(.pencil, n: 100_000, rng: &rng)
        _ = try roundTrip([NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)])
    }

    @Test func densePage() throws {
        let page = Fixture.page(500, seed: 15)
        #expect(page.filter { $0.stroke.mask != nil }.count > 30)
        let back = try roundTrip(page)
        #expect(back.count == 500)
        let h = try NibInkFile.header(NibInkFile.encode(page))
        #expect(h.storedLength < h.bodyLength)
    }

    @Test func createdAtKeptToTheMillisecond() throws {
        var rng = SeededRNG(16)
        let dates: [Date] = [
            Date(timeIntervalSinceReferenceDate: 815_000_000.1234), Date(timeIntervalSinceReferenceDate: 815_000_000.1236),
            Date(timeIntervalSinceReferenceDate: 3.0005), Date(timeIntervalSinceReferenceDate: -86_400.9994),
            Date(timeIntervalSinceReferenceDate: 815_000_000), Date(timeIntervalSinceReferenceDate: 1_900_000_000.999),
        ]
        let strokes = dates.map { NibInkFile.Stroke(stroke: Fixture.stroke(.ballPen, n: 4, rng: &rng), createdAt: $0) }
        let back = try roundTrip(strokes)
        for (d, b) in zip(dates, back) {
            #expect(abs(b.createdAt.timeIntervalSince(d)) <= 0.0005 + 1e-9)
            #expect(b.createdAt.timeIntervalSinceReferenceDate == Double(Fixture.ms(d)) / 1000)
        }
    }

    @Test func extensionsKeptAndWrittenBack() throws {
        var rng = SeededRNG(17)
        let exts = [Data([1, 2, 3]), Data(), Data(repeating: 0xAB, count: 300)]
        let strokes = [
            NibInkFile.Stroke(stroke: Fixture.stroke(.pencil, n: 9, rng: &rng), createdAt: Fixture.epoch, extensions: exts),
            NibInkFile.Stroke(stroke: Fixture.stroke(.ballPen, n: 9, rng: &rng), createdAt: Fixture.epoch),
        ]
        let back = try roundTrip(strokes)
        #expect(back[0].extensions == exts && back[1].extensions.isEmpty)
    }

    @Test func visibleInReturnsExactlyTheStrokesWhoseBoundsMeet() throws {
        let page = Fixture.page(300, seed: 18)
        let data = NibInkFile.encode(page)
        let all = try NibInkFile.decode(data)
        let h = try NibInkFile.header(data)
        var rng = SeededRNG(19)
        for _ in 0..<40 {
            let rect = CGRect(x: rng.range(-50, 600), y: rng.range(-50, 800), width: rng.range(0, 300),
                              height: rng.range(0, 300))
            let got = try NibInkFile.decode(data, visibleIn: rect)
            let want = h.bounds.indices.filter { i in
                let b = h.bounds[i]
                return b.minX <= rect.maxX && b.maxX >= rect.minX && b.minY <= rect.maxY && b.maxY >= rect.minY
            }
            #expect(got.map(\.index) == want)
            for g in got { #expect(g.stroke == all[g.index]) }
        }
        // Every directory box holds its stroke's drawn bounds.
        for (b, s) in zip(h.bounds, all) {
            let d = s.stroke.bounds
            #expect(b.minX <= d.minX && b.minY <= d.minY && b.maxX >= d.maxX && b.maxY >= d.maxY)
            #expect(b.minX == b.minX.rounded() && b.maxY == b.maxY.rounded())
        }
        #expect(try NibInkFile.decode(data, visibleIn: .null).isEmpty)
    }

    @Test func constantChannelsAreStoredOnce() throws {
        // A ball pen stroke with a constant radius: one radius value, no pose.
        let pts = (0..<200).map { StrokePoint(x: Double($0), y: 0, t: Double($0) / 240, r: 0.99) }
        let s = EngineStroke(tool: .ballPen, color: .inkBlack, width: 1.98, points: pts)
        let data = NibInkFile.encode([NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)])
        let h = try NibInkFile.header(data)
        // Constant velocity in x and t: about 3 bytes per point before compression (x, y, t one byte each).
        #expect(h.bodyLength < 200 * 3 + 30)
        _ = try roundTrip([NibInkFile.Stroke(stroke: s, createdAt: Fixture.epoch)])
    }

    @Test func colourTableSharesColours() throws {
        var rng = SeededRNG(20)
        let strokes = (0..<50).map { _ in NibInkFile.Stroke(stroke: Fixture.stroke(.ballPen, n: 3, rng: &rng),
                                                            createdAt: Fixture.epoch) }
        let data = NibInkFile.encode(strokes)
        // Colour count sits right after the stroke count (one byte each here).
        #expect(Int(data[9]) <= Fixture.palette.count)
        _ = try roundTrip(strokes)
    }

    /// Out-of-range and non-finite input is clamped onto the grid; encode never traps.
    @Test func hostileInputEncodes() throws {
        let pts = [
            StrokePoint(x: .infinity, y: -.infinity, t: .nan, r: -3, force: .nan, altitude: .infinity, azimuth: .nan),
            StrokePoint(x: 1e300, y: -1e300, t: 1e300, r: 1e300, force: 1e300, altitude: -1, azimuth: 1e300),
            StrokePoint(x: 0, y: 0, t: -5, r: 0, force: -1, altitude: 9, azimuth: -1e300),
        ]
        let s = EngineStroke(tool: .pencil, color: InkColor(r: .nan, g: 2, b: -1, a: .infinity), width: 1, points: pts)
        let strokes = [NibInkFile.Stroke(stroke: s, createdAt: Date(timeIntervalSinceReferenceDate: 1e300))]
        let data = NibInkFile.encode(strokes)
        let back = try NibInkFile.decode(data)
        #expect(back[0].stroke.points == InkGrid.snapped(pts, tool: .pencil))
        #expect(NibInkFile.encode(back) == data)
    }
}
