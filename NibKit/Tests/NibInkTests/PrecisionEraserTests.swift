import CoreGraphics
import Foundation
import Testing
import NibEditing
import NibStroke

/// The Precision cut on Nib Ink is the eraser's circle on screen at any zoom, never more.
@Suite struct PrecisionEraserTests {
    /// A straight horizontal ball pen line, points every `step`, radius `r` (page points).
    func line(y: Double = 0, r: Double, step: Double = 2) -> EngineStroke {
        let pts = stride(from: 0.0, through: 400, by: step).map { StrokePoint(x: $0, y: y, t: $0 / 1000, r: r) }
        return EngineStroke(tool: .ballPen, color: .inkBlack, width: 2 * r, points: pts)
    }

    /// The gap the cut leaves in the ink along the line, page points: from the left piece's ink end (its
    /// last point plus its radius) to the right piece's ink start.
    func inkGap(_ pieces: [EngineStroke], r: Double) -> Double? {
        guard pieces.count == 2, let a = pieces[0].points.last, let b = pieces[1].points.first else { return nil }
        return (b.x - r) - (a.x + r)
    }

    /// A recorded session: page fit 1.08 screen points per page point, zoomed to 2.66;
    /// plus fit itself and a 4x zoom. A vertical eraser pass across the line: the ink gap on screen equals
    /// the slot's size (the ring PencilKit draws) within 1 pt, for every slot. Before the fix the radius
    /// was the size at fit (size / 1.08 / 2 page points), so at 2.66x the gap was 2.46 times the ring.
    /// The slots: 25, 50 and 100 pt on screen, fixed across zoom.
    @Test func slotsAreTheSlotSizes() {
        #expect(ToolState.defaultEraserSizes == [25, 50, 100])
        // A saved state from before (PencilKit-sized slots) moves to them; custom sizes stay.
        var old = ToolState(eraserSizes: [18, 32, 56])
        old.version = 3
        #expect(old.normalized().eraserSizes == [25, 50, 100])
        // An older build that ran in between clamped the new set to its 80.4 pt maximum and saved version 3.
        var clamped = ToolState(eraserSizes: [25, 50, 80.4])
        clamped.version = 3
        #expect(clamped.normalized().eraserSizes == [25, 50, 100])
        var custom = ToolState(eraserSizes: [20, 40, 60])
        custom.version = 3
        #expect(custom.normalized().eraserSizes == [20, 40, 60])
    }

    @Test(arguments: [1.08, 2.66, 4.0])
    func precisionCutIsTheCircleOnScreenAtAnyZoom(screenScale: Double) {
        for slot in 0..<3 {
            let tools = ToolState(tool: .eraser, eraserMode: .precision, eraserSizeIndex: slot)
            let size = tools.eraserSize
            let radius = tools.eraserRadius(screenScale: screenScale)
            for r in [0.6, 1.35, 3] {
                let eraser = StrokeErasing.Eraser(points: [CGPoint(x: 200.3, y: -60), CGPoint(x: 200.3, y: 60)], radius: radius)
                guard let pieces = StrokeErasing.cut(line(r: r), eraser: eraser), let gap = inkGap(pieces, r: r) else {
                    Issue.record("slot \(slot) r \(r): the pass did not cut the line in two")
                    continue
                }
                #expect(abs(gap * screenScale - size) <= 1,
                        "slot \(slot) (\(size) pt) at \(screenScale)x, pen r \(r): gap \(gap * screenScale) pt on screen")
            }
        }
    }

    /// The size keeps its place on screen when the zoom changes mid-session: the same slot gives the same
    /// screen radius at every zoom, and a size change takes effect at once.
    @Test func radiusFollowsZoomAndSizeChange() {
        var tools = ToolState(tool: .eraser, eraserMode: .precision, eraserSizeIndex: 0)
        for s in [0.5, 1.08, 2.66, 7.5] {
            #expect(abs(tools.eraserRadius(screenScale: s) * s - 12.5) < 1e-9)
        }
        tools.eraserSizeIndex = 2
        #expect(abs(tools.eraserRadius(screenScale: 2.66) * 2.66 - 50) < 1e-9)
        // Custom sizes are clamped to the size range.
        tools.eraserSizes = [4, 32, 200]
        tools.eraserSizeIndex = 0
        #expect(abs(tools.eraserRadius(screenScale: 1) - 8.2) < 1e-9)
        tools.eraserSizeIndex = 2
        #expect(abs(tools.eraserRadius(screenScale: 1) - 50) < 1e-9)
        tools.eraserMode = .stroke
        #expect(abs(tools.eraserRadius(screenScale: 2) - 2) < 1e-9)
    }

    /// Cut area against circle area on handwriting-like strokes: every cut end lies where the ink leaves the
    /// eraser's area (centre line at radius + pen radius from the eraser's path, within 0.3 page pt), so
    /// nothing outside the circle goes, and nothing of a kept piece is inside it.
    @Test func cutsEndOnTheCircleOnWavyStrokes() {
        var seed: UInt64 = 0x5EED_0004
        func next() -> Double {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        var ends = 0, worst = 0.0
        for _ in 0..<300 {
            let r = 0.5 + next() * 1.5
            var x = 20.0
            let amp = 4 + next() * 10, period = 3 + next() * 6
            let pts = (0..<160).map { i -> StrokePoint in
                x += 0.4 + next() * 2.4
                return StrokePoint(x: x, y: 100 + amp * sin(Double(i) / period) + (next() - 0.5), t: Double(i) / 240, r: r)
            }
            let stroke = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2 * r, points: pts)
            let cx = 60 + next() * 120
            let radius = 3 + next() * 12
            let path = [CGPoint(x: cx, y: 60), CGPoint(x: cx + (next() - 0.5) * 30, y: 100), CGPoint(x: cx, y: 140)]
            let eraser = StrokeErasing.Eraser(points: path, radius: radius)
            guard let pieces = StrokeErasing.cut(stroke, eraser: eraser) else { continue }
            let inner = StrokeErasing.Eraser(points: path, radius: radius - StrokeErasing.sliverTolerance)
            for p in pieces {
                #expect(!StrokeErasing.touches(p, eraser: inner), "a kept piece reaches into the eraser")
                for end in [p.points.first!, p.points.last!] where end != pts.first! && end != pts.last! {
                    let over = eraser.distance(to: end.point) - radius - r
                    worst = max(worst, over)
                    ends += 1
                }
            }
        }
        #expect(ends > 100)
        #expect(worst <= 0.3, "a cut ended \(worst) page pt outside the eraser's reach (over-cut)")
    }
}
