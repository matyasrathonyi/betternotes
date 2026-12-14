import CoreGraphics
import Foundation
import NibInkFile
import NibStroke
import Testing

/// Quantise once through the real file: strokes the app makes (the
/// builder with each tool's shaping, the precision eraser's masks, the standard eraser's pieces, lasso moves) come
/// back from `NibInkFile` with the same points, nib ratio, fitted pieces, visible region and pencil graphite: the
/// stroke drawn while writing is the stroke read back, bit for bit.
@Suite struct LiveStrokeFileTests {
    static let ink = InkColor(r: 0.12, g: 0.11, b: 0.4)

    /// A builder stroke along a cursive line with force, tilt and roll that change, in frames of 1 to 3 samples with
    /// a predicted sample now and then and late force updates, each tool with the app's shaping (InkEngine).
    static func drawn(_ tool: EngineTool, seed: UInt64, dash: StrokeDash? = nil, flatness: Double? = nil) -> EngineStroke {
        var style: StrokeStyle
        let tuning: StrokeBuilder.FilterTuning
        switch tool {
        case .ballPen:
            style = StrokeStyle(tool: .ballPen, color: ink, width: 1.37); tuning = .tunedBallPen(pageWidth: 612)
        case .fountainPen:
            style = StrokeStyle(tool: tool, color: ink, width: 2.13, feel: InkFeel(tipFlatness: flatness ?? 1.0 / 3), followsRoll: true)
            tuning = .tunedFountainPen(pageWidth: 612)
        case .brushPen:
            style = StrokeStyle(tool: tool, color: ink, width: 2.71, feel: InkFeel(tipFlatness: flatness ?? 0))
            tuning = .tunedBrushPen(pageWidth: 612)
        case .highlighter:
            style = StrokeStyle(tool: tool, color: ink, width: 9.17); tuning = .standard
        case .pencil:
            style = StrokeStyle(tool: tool, color: ink, width: 2.93); tuning = .standard
        }
        style.dash = dash
        var b = StrokeBuilder(style: style, tuning: tuning)
        var g = SyntheticInk.Generator(seed: seed)
        var t = 77.0123456, i = 0, est = 0
        let n = 320
        while i <= n {
            var batch: [InkSample] = [], index: [Int?] = []
            for _ in 0..<(1 + Int(g.next() * 3)) where i <= n {
                let u = Double(i) / Double(n), a = 2 * .pi * 4 * u
                t += (1.0 / 240) * (0.85 + 0.3 * g.next())
                batch.append(InkSample(x: 51.37 + 230 * u + 8 * sin(a) + 0.05 * g.next(), y: 221.17 - 10 * (1 - cos(a)),
                                       t: t, force: 0.2 + 2 * (0.5 + 0.5 * sin(3 * a)), altitude: 0.6 + 0.5 * u,
                                       azimuth: -2.5 + 5 * u, roll: 0.4 + u))
                index.append(est); est += 1; i += 1
            }
            b.add(batch, estimationIndex: index)
            if est > 6 { b.update(estimationIndex: est - 6, force: 1.7, altitude: nil, azimuth: nil) }
            if let last = batch.last, g.next() < 0.5 {
                var p = last; p.x += 1.3; p.t += 1.0 / 240
                b.setPredicted([p])
            }
        }
        b.dropPrediction()
        return b.finish()!
    }

    static func throughTheFile(_ e: EngineStroke) throws -> EngineStroke {
        let data = NibInkFile.encode([NibInkFile.Stroke(stroke: e, createdAt: Date(timeIntervalSinceReferenceDate: 8e8))])
        let back = try NibInkFile.decode(data)
        try #require(back.count == 1)
        return back[0].stroke
    }

    static func expectIdentical(_ e: EngineStroke, _ label: String) throws {
        let back = try throughTheFile(e)
        let changed = zip(e.pagePoints, back.points).filter { $0 != $1 }.count
        #expect(back.points.count == e.points.count && changed == 0, "\(label): \(changed) of \(e.points.count) points changed")
        #expect(back.nibRatio == e.nibRatio, "\(label): nib ratio")
        #expect(back.segments == e.segments, "\(label): fitted pieces")
        #expect(back.pageMask == e.pageMask, "\(label): visible region")
        #expect(back.bounds == e.bounds, "\(label): bounds")
        if e.tool == .pencil, e.transform == .identity {
            #expect(GraphiteEntry(stroke: back).stamps == GraphiteEntry(stroke: e).stamps, "\(label): graphite")
        }
    }

    @Test func liveStrokesOfEveryToolAreTheStoredStrokes() throws {
        for seed: UInt64 in [1, 2, 3] {
            for tool in EngineTool.allCases { try Self.expectIdentical(Self.drawn(tool, seed: seed), "\(tool) seed \(seed)") }
            try Self.expectIdentical(Self.drawn(.brushPen, seed: seed, flatness: 0.5), "brush flat nib seed \(seed)")
            try Self.expectIdentical(Self.drawn(.fountainPen, seed: seed, flatness: 0), "fountain round nib seed \(seed)")
            try Self.expectIdentical(Self.drawn(.ballPen, seed: seed, dash: .dashed), "dashed seed \(seed)")
            try Self.expectIdentical(Self.drawn(.fountainPen, seed: seed, dash: .dotted), "dotted seed \(seed)")
            try Self.expectIdentical(Self.drawn(.brushPen, seed: seed, dash: .dashDotted), "dash-dotted seed \(seed)")
        }
    }

    static func eraser(across e: EngineStroke, at u: Double, radius: Double = 3.1) -> StrokeErasing.Eraser {
        let p = e.pagePoints[Int(Double(e.points.count - 1) * u)]
        return StrokeErasing.Eraser(points: [CGPoint(x: p.x - 7.31, y: p.y - 9.17), CGPoint(x: p.x + 6.13, y: p.y + 8.71)],
                                    radius: radius)
    }

    @Test func erasedAndMovedStrokesAreTheStoredStrokes() throws {
        for tool in EngineTool.allCases {
            let e = Self.drawn(tool, seed: 9)
            let masked = try #require(StrokeErasing.mask(e, eraser: Self.eraser(across: e, at: 0.4))?.first)
            try Self.expectIdentical(masked, "\(tool) masked")
            let pieces = try #require(StrokeErasing.removeSegments(e, eraser: Self.eraser(across: e, at: 0.6)))
            for (k, p) in pieces.enumerated() { try Self.expectIdentical(p, "\(tool) piece \(k)") }
            for t in [CGAffineTransform(translationX: 13.3713, y: -4.20417),
                      CGAffineTransform(rotationAngle: 0.3141).translatedBy(x: 40.123, y: -7.77),
                      CGAffineTransform(a: 1.234, b: 0, c: 0, d: 0.876, tx: -11.1, ty: 19.03)] {
                var m = masked
                m.transform = t
                try Self.expectIdentical(m, "\(tool) masked, moved by \(t)")
            }
        }
        let dashed = Self.drawn(.ballPen, seed: 4, dash: .dashed)
        for (k, p) in try #require(StrokeErasing.removeSegments(dashed, eraser: Self.eraser(across: dashed, at: 0.5))).enumerated() {
            try Self.expectIdentical(p, "dashed piece \(k)")
        }
    }

    /// The builder's output needs no snapping: it is on the grid already.
    @Test func builderStrokesAreOnTheGrid() {
        for tool in EngineTool.allCases {
            let e = Self.drawn(tool, seed: 5)
            #expect(InkGrid.snapped(e) == e, "\(tool)")
        }
        let flat = Self.drawn(.brushPen, seed: 5, flatness: 0.5)
        #expect(flat.nibRatio < 1 && InkGrid.snapped(flat) == flat)
        #expect(Set(flat.points.map(\.azimuth)).count >= 1 && flat.points.allSatisfy { $0.force == 0 })
    }
}
