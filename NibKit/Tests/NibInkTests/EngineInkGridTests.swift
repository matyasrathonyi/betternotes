import AppKit
import CoreGraphics
import Foundation
import NibStroke
import NibInkFile
import Testing
@testable import NibInk

/// Quantise once through PencilKit: a stroke on the ink file's grid that the app
/// keeps as a PKStroke (`EngineInk.encode`) and reads again (`EngineInk.decode`: page show, undo, lasso) comes back
/// with the same points, nib ratio, mask and pieces, bit for bit.
@Suite(.serialized) @MainActor struct EngineInkGridTests {
    init() { _ = InkHost.ready }

    static let ink = NibStroke.InkColor(r: 0.12, g: 0.11, b: 0.4)

    /// A builder stroke (the app's shaping per tool) along a cursive line with changing force and tilt.
    static func drawn(_ tool: EngineTool, seed: UInt64 = 1, dash: StrokeDash? = nil, flatness: Double? = nil) -> EngineStroke {
        var style: StrokeStyle
        let tuning: StrokeBuilder.FilterTuning
        switch tool {
        case .ballPen:
            style = StrokeStyle(tool: .ballPen, color: ink, width: 1.37); tuning = .tunedBallPen(pageWidth: 612)
        case .fountainPen:
            style = StrokeStyle(tool: tool, color: ink, width: 2.13, feel: InkFeel()); tuning = .tunedFountainPen(pageWidth: 612)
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
        var t = 77.0123456
        for i in 0...300 {
            let u = Double(i) / 300, a = 2 * .pi * 4 * u
            t += (1.0 / 240) * (0.85 + 0.3 * g.next())
            b.add([InkSample(x: 51.37 + 210 * u + 8 * sin(a), y: 221.17 - 10 * (1 - cos(a)), t: t,
                             force: 0.2 + 2 * (0.5 + 0.5 * sin(3 * a)), altitude: 0.6 + 0.5 * u, azimuth: -2.5 + 5 * u)],
                  estimationIndex: [i])
        }
        b.dropPrediction()
        return b.finish()!
    }

    func expectSame(_ e: EngineStroke, _ back: EngineStroke?, _ label: String, mask: Bool = true) {
        guard let back else { Issue.record("\(label): not an engine stroke after encode"); return }
        let changed = zip(e.pagePoints, back.points).filter { $0 != $1 }
        var fields: Set<String> = []
        for (a, b) in changed {
            if a.x != b.x || a.y != b.y { fields.insert("position") }
            if a.t != b.t { fields.insert("time") }
            if a.r != b.r { fields.insert("radius") }
            if a.force != b.force { fields.insert("force \(a.force) -> \(b.force)") }
            if a.altitude != b.altitude { fields.insert("altitude") }
            if a.azimuth != b.azimuth { fields.insert("azimuth") }
        }
        #expect(back.points.count == e.points.count && changed.isEmpty,
                "\(label): \(changed.count) of \(e.points.count) points changed: \(fields.sorted().prefix(4))")
        #expect(back.nibRatio == e.nibRatio, "\(label): nib ratio \(back.nibRatio) vs \(e.nibRatio)")
        #expect(back.segments == e.segments, "\(label): pieces")
        if mask { #expect(back.pageMask == e.pageMask, "\(label): visible region") }
    }

    @Test func rulerLineIsOnTheGrid() {
        for tool in EngineTool.allCases {
            let e = RulerLine.engineStroke(from: CGPoint(x: 10.123456, y: 20.98765), to: CGPoint(x: 301.7071, y: 77.3333),
                                           style: StrokeStyle(tool: tool, color: Self.ink, width: 2.345))
            #expect(InkGrid.snapped(e) == e)
            expectSame(e, try? NibDrawing(fileData: NibDrawing(strokes: [e]).fileData()).strokes.first, "ruler \(tool)")
        }
    }
}
