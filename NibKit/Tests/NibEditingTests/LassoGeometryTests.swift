import CoreGraphics
import Foundation
import NibFormat
import Testing
@testable import NibEditing

@Suite struct LassoGeometryTests {
    let square = LassoPolygon(points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0),
                                       CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)])

    /// A horizontal line of samples from x0 to x1 at height y, one every 2 points.
    func line(_ x0: CGFloat, _ x1: CGFloat, y: CGFloat = 50) -> [CGPoint] {
        stride(from: x0, through: x1, by: 2).map { CGPoint(x: $0, y: y) }
    }

    @Test func pointInPolygonConvexAndConcave() {
        #expect(square.contains(CGPoint(x: 50, y: 50)))
        #expect(!square.contains(CGPoint(x: 150, y: 50)))
        #expect(!square.contains(CGPoint(x: -1, y: 50)))
        // A U shape: the notch between the arms is outside.
        let u = LassoPolygon(points: [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 70),
                                      CGPoint(x: 70, y: 70), CGPoint(x: 70, y: 0), CGPoint(x: 100, y: 0),
                                      CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)])
        #expect(u.contains(CGPoint(x: 15, y: 20)))
        #expect(u.contains(CGPoint(x: 85, y: 20)))
        #expect(!u.contains(CGPoint(x: 50, y: 20)))
        #expect(u.contains(CGPoint(x: 50, y: 90)))
    }

    @Test func rasterMaskAgreesWithRayCasting() {
        var rng = SystemRandomNumberGenerator()
        var loop: [CGPoint] = []
        for a in stride(from: 0.0, to: 2 * Double.pi, by: 0.1) {
            let r = 150 + 60 * sin(a * 5)
            loop.append(CGPoint(x: 300 + cos(a) * r, y: 300 + sin(a) * r))
        }
        let poly = LassoPolygon(points: loop)
        var disagree = 0, total = 0
        for _ in 0..<20_000 {
            let p = CGPoint(x: CGFloat.random(in: 50...550, using: &rng), y: CGFloat.random(in: 50...550, using: &rng))
            total += 1
            if poly.contains(p) != poly.containsExact(p) { disagree += 1 }
        }
        // Only points within a cell of an edge may differ.
        #expect(Double(disagree) / Double(total) < 0.01, "\(disagree) of \(total)")
    }

    @Test func rectangleModeIsAFourPointPolygon() {
        let r = LassoPolygon.rectangle(CGRect(x: 100, y: 100, width: -50, height: -50))
        #expect(r.points.count == 4)
        #expect(r.bounds == CGRect(x: 50, y: 50, width: 50, height: 50))
        #expect(r.contains(CGPoint(x: 75, y: 75)))
        #expect(!r.contains(CGPoint(x: 40, y: 75)))
    }

    /// Any ink inside the loop selects the whole stroke.
    @Test func anyInkInsideSelectsTheStroke() {
        // Half, about 30%, and a few percent inside.
        #expect(LassoGeometry.selectsStroke(samples: line(0, 198), polygon: square))
        let thirty = line(40, 238)
        let f = LassoGeometry.fractionInside(thirty, square)
        #expect(f > 0.25 && f < 0.35)
        #expect(LassoGeometry.selectsStroke(samples: thirty, polygon: square))
        #expect(LassoGeometry.selectsStroke(samples: line(96, 294), polygon: square))
        // Wholly inside and wholly outside.
        #expect(LassoGeometry.selectsStroke(samples: line(10, 90), polygon: square))
        #expect(!LassoGeometry.selectsStroke(samples: line(110, 190), polygon: square))
        #expect(!LassoGeometry.selectsStroke(samples: [], polygon: square))
    }

    @Test func aLoopCrossingBetweenSamplesOrGrazingTheInkSelects() {
        // A thin loop between two samples 20 pt apart: neither sample is inside, the centre line crosses it.
        let slit = LassoPolygon(points: [CGPoint(x: 48, y: 0), CGPoint(x: 52, y: 0), CGPoint(x: 52, y: 100), CGPoint(x: 48, y: 100)])
        #expect(LassoGeometry.selectsStroke(samples: [CGPoint(x: 40, y: 50), CGPoint(x: 60, y: 50)], polygon: slit))
        // A line 3 pt below the square: its ink (radius 4) reaches in, radius 2 does not.
        let below = [CGPoint(x: 20, y: 103), CGPoint(x: 80, y: 103)]
        #expect(LassoGeometry.selectsStroke(samples: below, polygon: square, radius: 4))
        #expect(!LassoGeometry.selectsStroke(samples: below, polygon: square, radius: 2))
    }

    @Test func dotsNeedOnlyOneSampleInside() {
        #expect(LassoGeometry.selectsStroke(samples: [CGPoint(x: 50, y: 50)], polygon: square))
        #expect(LassoGeometry.selectsStroke(samples: [CGPoint(x: 150, y: 50), CGPoint(x: 99, y: 50)], polygon: square))
        #expect(!LassoGeometry.selectsStroke(samples: [CGPoint(x: 150, y: 50)], polygon: square))
        #expect(LassoGeometry.selectsStroke(samples: [CGPoint(x: 103, y: 50)], polygon: square, radius: 4))
    }

    @Test func objectRuleCentreOrHalfTheGrid() {
        // Centre inside.
        #expect(LassoGeometry.selectsObject(frame: CGRect(x: 50, y: 50, width: 80, height: 80), polygon: square))
        // Centre outside and only the left grid column (3 of 9) inside.
        #expect(LassoGeometry.selectsObject(frame: CGRect(x: 90, y: 10, width: 30, height: 30), polygon: square) == false)
        // A frame much larger than the lasso around it: centre outside the loop, few grid points: no.
        #expect(!LassoGeometry.selectsObject(frame: CGRect(x: 80, y: -200, width: 400, height: 400), polygon: square))
        // Disjoint.
        #expect(!LassoGeometry.selectsObject(frame: CGRect(x: 200, y: 200, width: 20, height: 20), polygon: square))
        // Rotated 45 degrees: the corners move, the centre test still holds.
        #expect(LassoGeometry.selectsObject(frame: CGRect(x: 30, y: 30, width: 40, height: 40), rotation: .pi / 4,
                                            polygon: square))
    }

    @Test func gridRuleCatchesAnObjectWhoseCentreIsJustOutside() {
        // An L-shaped lasso whose notch holds the centre of the frame but covers most of its grid.
        let l = LassoPolygon(points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 45),
                                      CGPoint(x: 55, y: 45), CGPoint(x: 55, y: 55), CGPoint(x: 100, y: 55),
                                      CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)])
        let frame = CGRect(x: 10, y: 10, width: 80, height: 80) // centre (50, 50) is inside; move it into the notch
        #expect(LassoGeometry.selectsObject(frame: frame, polygon: l))
        let notched = CGRect(x: 20, y: 10, width: 80, height: 80) // centre (60, 50) in the notch
        #expect(!l.contains(CGPoint(x: notched.midX, y: notched.midY)))
        #expect(LassoGeometry.selectsObject(frame: notched.insetBy(dx: 1, dy: 1), polygon: l))
    }

    @Test func filterAndPrefilter() {
        let strokes: [[CGPoint]] = [line(10, 90), line(300, 400), line(10, 90, y: 20)]
        var sampled: [Int] = []
        let objects = [LassoObject(id: "t", kind: .text, frame: CGRect(x: 20, y: 20, width: 30, height: 20)),
                       LassoObject(id: "i", kind: .image, frame: CGRect(x: 40, y: 40, width: 30, height: 20)),
                       LassoObject(id: "far", kind: .image, frame: CGRect(x: 500, y: 500, width: 30, height: 20))]
        let bounds: (Int) -> CGRect = { i in LassoPolygon(points: strokes[i]).bounds.insetBy(dx: -1, dy: -1) }
        let all = LassoGeometry.select(strokeCount: strokes.count, strokeBounds: bounds,
                                       strokeSamples: { sampled.append($0); return strokes[$0] },
                                       objects: objects, polygon: square)
        #expect(all.strokes == IndexSet([0, 2]))
        #expect(all.objects == ["t", "i"])
        // The far stroke was never sampled.
        #expect(sampled == [0, 2])

        let noInk = LassoGeometry.select(strokeCount: strokes.count, strokeBounds: bounds, strokeSamples: { strokes[$0] },
                                         objects: objects, polygon: square,
                                         filter: LassoFilter(handwriting: false, images: true, textBoxes: false))
        #expect(noInk.strokes.isEmpty)
        #expect(noInk.objects == ["i"])
    }

    @Test func tinyLassoSelectsNothing() {
        let tiny = LassoPolygon(points: [CGPoint(x: 50, y: 50), CGPoint(x: 50.2, y: 50)])
        let r = LassoGeometry.select(strokeCount: 1, strokeBounds: { _ in .infinite }, strokeSamples: { _ in [CGPoint(x: 50, y: 50)] },
                                     objects: [], polygon: tiny)
        #expect(r.strokes.isEmpty)
    }

    @Test func simplifyKeepsSpacingAndEnd() {
        let pts = (0...100).map { CGPoint(x: CGFloat($0) * 0.5, y: 0) }
        let s = LassoGeometry.simplify(pts, minDistance: 2)
        #expect(s.first == pts.first)
        #expect(s.last == pts.last)
        #expect(s.count == 26)
        for (a, b) in zip(s, s.dropFirst().dropLast()) { #expect(hypot(b.x - a.x, b.y - a.y) >= 2) }
    }

    @Test func smoothedPassesThroughControlPoints() {
        let pts = square.points
        let s = LassoGeometry.smoothed(pts, segments: 5)
        #expect(s.count == 20)
        for (k, p) in pts.enumerated() { #expect(s[k * 5] == p) }
    }

    @Test func hitObjectPicksTopmost() {
        let objects = [LassoObject(id: "back", kind: .image, frame: CGRect(x: 0, y: 0, width: 100, height: 100)),
                       LassoObject(id: "front", kind: .text, frame: CGRect(x: 50, y: 50, width: 100, height: 100))]
        #expect(LassoGeometry.hitObject(at: CGPoint(x: 75, y: 75), in: objects) == "front")
        #expect(LassoGeometry.hitObject(at: CGPoint(x: 25, y: 25), in: objects) == "back")
        #expect(LassoGeometry.hitObject(at: CGPoint(x: 300, y: 25), in: objects) == nil)
    }

    @Test func resizeScalesUniformlyFromTheOppositeCorner() {
        let b = CGRect(x: 100, y: 100, width: 200, height: 100)
        let (s, anchor) = SelectionTransform.resize(b, corner: .bottomRight, to: CGPoint(x: 500, y: 300))
        #expect(anchor == CGPoint(x: 100, y: 100))
        #expect(abs(s - 2) < 0.0001)
        let t = SelectionTransform.scale(s, about: anchor)
        let r = SelectionTransform.apply(t, to: b)
        #expect(abs(r.minX - 100) < 0.001 && abs(r.minY - 100) < 0.001)
        #expect(abs(r.width - 400) < 0.001 && abs(r.height - 200) < 0.001)
        // Dragging past the anchor clamps to a small positive size, never flips.
        let (tiny, _) = SelectionTransform.resize(b, corner: .topLeft, to: CGPoint(x: 900, y: 900), minSide: 12)
        #expect(abs(tiny - 12.0 / 200.0) < 0.0001)
    }

    @Test func movingAndResizingObjects() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let text = TextObject(header: ObjectHeader(id: "t", z: "Zz", frame: Rect(x: 10, y: 10, w: 100, h: 30)),
                              text: "Hi", style: TextStyle(font: "modern", size: 22, padding: 6),
                              runs: [TextRun(start: 0, length: 1, size: 30)])
        let moved = SelectionTransform.apply(CGAffineTransform(translationX: 5, y: -3), to: .text(text), now: now)
        guard case .text(let m) = moved else { Issue.record("not text"); return }
        #expect(m.header.frame == Rect(x: 15, y: 7, w: 100, h: 30))
        #expect(m.style.size == 22)
        #expect(m.header.modifiedAt == now)

        let doubled = SelectionTransform.apply(SelectionTransform.scale(2, about: CGPoint(x: 10, y: 10)), to: .text(text))
        guard case .text(let d) = doubled else { Issue.record("not text"); return }
        #expect(d.header.frame == Rect(x: 10, y: 10, w: 200, h: 60))
        #expect(d.style.size == 44)
        #expect(d.style.padding == 12)
        #expect(d.runs[0].size == 60)

        let image = ImageObject(header: ObjectHeader(id: "i", z: "Zy", frame: Rect(x: 0, y: 0, w: 50, h: 40)),
                                asset: "assets/x.png", pixelSize: Size(w: 100, h: 80))
        guard case .image(let i) = SelectionTransform.apply(SelectionTransform.scale(0.5, about: .zero), to: .image(image)) else {
            Issue.record("not image"); return
        }
        #expect(i.header.frame == Rect(x: 0, y: 0, w: 25, h: 20))
    }

    @Test func threeThousandStrokesSelectQuickly() {
        // 3000 handwriting-like strokes of 60 samples on a Letter page; a lasso around a third of it.
        var strokes: [[CGPoint]] = []
        strokes.reserveCapacity(3000)
        for k in 0..<3000 {
            let x0 = CGFloat(20 + (k % 10) * 58)
            let y0 = 20 + CGFloat((k / 10) % 300) * 2.5
            var pts: [CGPoint] = []
            for j in 0..<60 {
                let f = CGFloat(j)
                pts.append(CGPoint(x: x0 + f * 0.9, y: y0 + sin(f / 4) * 3))
            }
            strokes.append(pts)
        }
        let bounds = strokes.map { LassoPolygon(points: $0).bounds }
        var lasso: [CGPoint] = []
        for a in stride(from: 0.0, to: 2 * Double.pi, by: 0.05) {
            lasso.append(CGPoint(x: 300 + cos(a) * 200, y: 400 + sin(a) * 250))
        }
        let polygon = LassoPolygon(points: lasso)
        let clock = ContinuousClock()
        var result = (strokes: IndexSet(), objects: [String]())
        let elapsed = clock.measure {
            result = LassoGeometry.select(strokeCount: strokes.count, strokeBounds: { bounds[$0] },
                                          strokeSamples: { strokes[$0] }, objects: [], polygon: polygon)
        }
        let ms = Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
        print("lasso 3000 strokes: \(result.strokes.count) selected in \(String(format: "%.1f", ms)) ms")
        #expect(result.strokes.count > 300)
        // Debug build on the host; the spec's device budget is 50 ms for release.
        #expect(ms < 100)
    }

    /// The bounds fast path picks exactly the strokes the samples alone would pick.
    @Test func coverageFastPathMatchesSampling() {
        var rng = SystemRandomNumberGenerator()
        var strokes: [[CGPoint]] = []
        for _ in 0..<1500 {
            let x0 = CGFloat.random(in: 0...600, using: &rng), y0 = CGFloat.random(in: 0...780, using: &rng)
            let len = Int.random(in: 1...50, using: &rng)
            strokes.append((0..<len).map { j in
                CGPoint(x: x0 + CGFloat(j) * 1.3, y: y0 + sin(CGFloat(j) / 3) * CGFloat.random(in: 0...12, using: &rng))
            })
        }
        let bounds = strokes.map { s -> CGRect in
            let b = LassoPolygon(points: s).bounds
            return b.isNull ? CGRect(origin: s[0], size: .zero) : b.insetBy(dx: -1, dy: -1)
        }
        // A concave loop (a star), where corner tests alone would be wrong.
        var lasso: [CGPoint] = []
        for k in 0..<20 {
            let a = Double(k) / 20 * 2 * Double.pi
            let r: Double = k % 2 == 0 ? 300 : 110
            lasso.append(CGPoint(x: 310 + cos(a) * r, y: 400 + sin(a) * r))
        }
        let polygon = LassoPolygon(points: lasso)
        let fast = LassoGeometry.select(strokeCount: strokes.count, strokeBounds: { bounds[$0] },
                                        strokeSamples: { strokes[$0] }, objects: [], polygon: polygon).strokes
        var slow = IndexSet()
        for i in strokes.indices where polygon.bounds.intersects(bounds[i])
            && LassoGeometry.selectsStroke(samples: strokes[i], polygon: polygon) { slow.insert(i) }
        #expect(fast == slow)
        #expect(fast.count > 50)
    }
}

/// Shrinking a selection never sets text sizes to 0,
/// and the resize stops where the content would become invisible.
@Suite struct ResizeFloorTests {
    @Test func shrinkingToMinimumKeepsTextSize() {
        let t = TextObject(header: ObjectHeader(z: "Zz", frame: Rect(x: 0, y: 0, w: 200, h: 40)),
                           text: "Note", style: TextStyle(font: "modern", size: 17),
                           runs: [TextRun(start: 0, length: 2, size: 30)])
        // A 1000 pt wide selection dragged to the 12 pt minimum: scale 0.012.
        let r = SelectionTransform.resize(CGRect(x: 0, y: 0, width: 1000, height: 300), corner: .bottomRight,
                                          to: CGPoint(x: -5000, y: -5000))
        let down = SelectionTransform.apply(SelectionTransform.scale(r.scale, about: r.anchor), to: .text(t))
        guard case .text(let small) = down else { Issue.record("not text"); return }
        #expect(small.style.size >= SelectionTransform.minTextSize)
        #expect((small.runs[0].size ?? 0) >= SelectionTransform.minTextSize)
        let up = SelectionTransform.apply(SelectionTransform.scale(1 / r.scale, about: r.anchor), to: .text(small))
        guard case .text(let back) = up else { Issue.record("not text"); return }
        #expect(back.style.size > 1)
    }

    @Test func resizeStopsAtTheContentFloor() {
        let m = SelectionTransform.minimumScale(textSizes: [17, 22], strokeWidths: [5, 0.5])
        #expect(abs(m - 1.0 / 17) < 0.0001)
        #expect(abs(SelectionTransform.minimumScale(textSizes: [], strokeWidths: [2]) - 0.125) < 0.0001)
        #expect(SelectionTransform.minimumScale(textSizes: [], strokeWidths: []) == 0)
        #expect(SelectionTransform.minimumScale(textSizes: [0.5], strokeWidths: []) == 1)
        let r = SelectionTransform.resize(CGRect(x: 0, y: 0, width: 1000, height: 300), corner: .bottomRight,
                                          to: CGPoint(x: -5000, y: -5000), minScale: m)
        #expect(abs(r.scale - m) < 0.0001)
        let t = TextObject(header: ObjectHeader(z: "Zz", frame: Rect(x: 0, y: 0, w: 200, h: 40)),
                           text: "Note", style: TextStyle(font: "modern", size: 17))
        guard case .text(let small) = SelectionTransform.apply(SelectionTransform.scale(r.scale, about: r.anchor), to: .text(t)),
              case .text(let back) = SelectionTransform.apply(SelectionTransform.scale(1 / r.scale, about: r.anchor), to: .text(small))
        else { Issue.record("not text"); return }
        #expect(small.style.size == 1)
        #expect(back.style.size == 17)
    }
}
