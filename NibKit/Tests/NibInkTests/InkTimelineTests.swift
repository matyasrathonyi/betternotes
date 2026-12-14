import CoreGraphics
import Foundation
import Testing
import NibInkFile
import NibStroke
@testable import NibInk

/// `InkTimeline`, the clock behind `InkAnimationView` (prefix cut at a clock time, pauses, groups for
/// progress mode, palette slots), and the placeholder drawings under App/Onboarding/Visuals.
struct InkTimelineTests {
    static let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static let black = InkColor(r: 0, g: 0, b: 0), blue = InkColor(r: 0, g: 0, b: 1)

    /// A straight stroke with `n + 1` points over `duration` seconds, t from 0.
    static func line(y: Double, duration: Double, n: Int = 10, color: InkColor = black) -> EngineStroke {
        EngineStroke(tool: .ballPen, color: color, width: 2, points: (0...n).map { i in
            let u = Double(i) / Double(n)
            return StrokePoint(x: 10 + 100 * u, y: y, t: u * duration, r: 1)
        })
    }

    /// Strokes committed at the given pen-up times (seconds after `base`).
    static func timeline(_ items: [(EngineStroke, Double)], maxPause: Double = 0.3, groupPause: Double = 0.5) -> InkTimeline {
        InkTimeline(items.map { ($0.0, base.addingTimeInterval($0.1)) }, maxPause: maxPause, groupPause: groupPause)
    }

    @Test func startsFromCommitDateMinusDurationAndCapsPauses() {
        // Stroke A: pen down 0, up 1. B: down 1.1 (pause 0.1), up 1.6. C: down 5.6 (pause 4, capped to 0.3), up 6.6.
        let t = Self.timeline([(Self.line(y: 0, duration: 1), 1), (Self.line(y: 10, duration: 0.5), 1.6),
                               (Self.line(y: 20, duration: 1), 6.6)])
        let e = t.entries
        #expect(e.count == 3)
        #expect(abs(e[0].start - 0) < 1e-9 && abs(e[0].duration - 1) < 1e-9)
        #expect(abs(e[1].start - 1.1) < 1e-6)
        #expect(abs(e[2].start - (1.6 + 0.3)) < 1e-6)
        #expect(abs(t.duration - 2.9) < 1e-6)
        #expect(e.map(\.group) == [0, 0, 1])
        #expect(t.groupCount == 2)
    }

    @Test func overlappingCommitDatesNeverRunBackwards() {
        // B's pen-down computed from its date lies before A's pen-up: no negative pause.
        let t = Self.timeline([(Self.line(y: 0, duration: 1), 1), (Self.line(y: 10, duration: 2), 1.5)])
        #expect(t.entries[1].start >= t.entries[0].end)
        #expect(t.groupCount == 1)
    }

    @Test func movesTheDrawingToTheMarginAndSizesWithIt() {
        let t = Self.timeline([(Self.line(y: 50, duration: 1), 1)])
        let b = t.entries[0].stroke.bounds, m = InkTimeline.defaultMargin
        #expect(abs(b.minX - m) < 0.02 && abs(b.minY - m) < 0.02)
        #expect(abs(t.size.width - b.width - 2 * m) < 0.02 && abs(t.size.height - b.height - 2 * m) < 0.02)
        let bare = InkTimeline([(Self.line(y: 50, duration: 1), Self.base)], margin: 0)
        #expect(abs(bare.entries[0].stroke.bounds.minX) < 0.02)
    }

    /// A closed box stroke from `(x, y)` sized `w` by `h`, `duration` seconds.
    static func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, duration: Double = 0.6,
                    color: InkColor = black, r: Double = 1) -> EngineStroke {
        let corners = [(x, y), (x + w, y), (x + w, y + h), (x, y + h), (x, y)]
        var pts: [StrokePoint] = []
        for i in 0..<40 {
            let u = Double(i) / 39 * 4, k = min(Int(u), 3), f = u - Double(k)
            let a = corners[k], b = corners[k + 1]
            pts.append(StrokePoint(x: a.0 + (b.0 - a.0) * f, y: a.1 + (b.1 - a.1) * f, t: Double(i) / 39 * duration, r: r))
        }
        return EngineStroke(tool: .ballPen, color: color, width: 2, points: pts)
    }

    @Test func groupsAreWholeObjects() {
        // A shelf line, a notebook standing on it (touching the line), a pause, the notebook's label inside it,
        // a pause, a second notebook beside it.
        let shelf = EngineStroke(tool: .ballPen, color: Self.black, width: 2, points: (0...10).map {
            StrokePoint(x: Double($0) * 30, y: 200, t: Double($0) * 0.05, r: 1)
        })
        let label = EngineStroke(tool: .ballPen, color: Self.black, width: 2, points: (0...4).map {
            StrokePoint(x: 20 + Double($0) * 5, y: 120, t: Double($0) * 0.02, r: 1)
        })
        let t = Self.timeline([(shelf, 0.5), (Self.box(10, 100, 40, 100), 2), (label, 3.5),
                               (Self.box(60, 100, 40, 100), 5)])
        #expect(t.entries.map(\.group) == [0, 1, 1, 2])
        #expect(InkTimeline.inside(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 2, y: 2, width: 10, height: 10)))
        #expect(!InkTimeline.inside(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 20, y: 0, width: 10, height: 10)))
    }

    @Test func edgesAndCapsStayInsideThePicture() throws {
        // Ink that reaches the drawing's bounds on all four sides (a box and a diagonal, round caps, 6 pt wide).
        var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: Self.black, width: 6))
        b.add((0...60).map { i in
            let u = Double(i) / 60
            return InkSample(x: 10 + 200 * u, y: 10 + 120 * u, t: u * 0.4, force: 0.6, altitude: 1, azimuth: 0.8)
        })
        let diagonal = try #require(b.finish())
        let t = Self.timeline([(Self.box(10, 10, 200, 120), 0.6), (diagonal, 1.2)])
        let scale: CGFloat = 2
        let img = try #require(EngineInk.image(of: t.entries.map(\.stroke), rect: CGRect(origin: .zero, size: t.size),
                                               scale: scale))
        let w = img.width, h = img.height
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = try #require(ctx.data).bindMemory(to: UInt8.self, capacity: w * h * 4)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { px[(y * w + x) * 4 + 3] }
        var ring = 0, inkNearEdge = 0
        let m = Int(InkTimeline.defaultMargin * Double(scale))
        for x in 0..<w {
            for y in 0..<h {
                let d = min(x, y, w - 1 - x, h - 1 - y)
                if d < 2, alpha(x, y) > 0 { ring += 1 }
                if d >= m - 1, d <= m + 2, alpha(x, y) > 0 { inkNearEdge += 1 }
            }
        }
        #expect(ring == 0, "ink in the outer two pixel rings: \(ring)")
        #expect(inkNearEdge > 100, "the box's ink reaches the margin: \(inkNearEdge)")
    }

    @Test func frameCutsTheStrokeUnderWayAtTheClock() {
        let t = Self.timeline([(Self.line(y: 0, duration: 1), 1), (Self.line(y: 10, duration: 1), 2.2)])
        // Before anything.
        var f = t.frame(at: -0.1)
        #expect(f.finished == 0 && f.partial == nil)
        // A at 0.45 s: points with t <= 0.45 are 0, 0.1, ..., 0.4.
        f = t.frame(at: 0.45)
        #expect(f.finished == 0 && f.partial?.points.count == 5)
        // In the pause between A and B: A finished, nothing under way.
        f = t.frame(at: 1.1)
        #expect(f.finished == 1 && f.partial == nil)
        // B at its first point exactly.
        f = t.frame(at: t.entries[1].start)
        #expect(f.finished == 1 && f.partial?.points.count == 1)
        // The end: all finished.
        f = t.frame(at: t.duration)
        #expect(f.finished == 2 && f.partial == nil)
        f = t.frame(at: 1e9)
        #expect(f.finished == 2 && f.partial == nil)
    }

    @Test func prefixKeepsStyleAndAtLeastOnePoint() {
        let s = Self.line(y: 0, duration: 1, color: Self.blue)
        let p = InkTimeline.prefix(s, upTo: -1)
        #expect(p.points.count == 1 && p.color == Self.blue && p.tool == s.tool && p.width == s.width)
        #expect(InkTimeline.prefix(s, upTo: 5) == s)
    }

    @Test func progressShowsTheBaseThenOneGroupPerStep() {
        // 11 groups: a shelf and ten notebooks (each its own group, 1 s apart).
        var items: [(EngineStroke, Double)] = []
        for g in 0..<11 { items.append((Self.line(y: Double(g) * 10, duration: 0.2), Double(g) + 0.2)) }
        let t = Self.timeline(items)
        #expect(t.groupCount == 11)
        #expect(t.groupsShown(progress: 0) == 1)
        #expect(t.groupsShown(progress: 0.09) == 1)
        #expect(t.groupsShown(progress: 0.1) == 2)
        #expect(t.groupsShown(progress: 0.55) == 6)
        #expect(t.groupsShown(progress: 0.999) == 10)
        #expect(t.groupsShown(progress: 1) == 11)
        #expect(t.groupsShown(progress: 7) == 11)
        #expect(t.groupsShown(progress: -1) == 1)
        #expect(t.groupsShown(progress: .nan) == 1)
        #expect(t.groupsShown(progress: 0.5, base: 0) == 5)
        #expect(t.strokeCount(groups: 3) == 3)
        #expect(t.strokeCount(groups: 99) == 11)
        #expect(abs(t.endClock(strokes: 3) - t.entries[2].end) < 1e-12)
        #expect(t.endClock(strokes: 0) == 0)
        #expect(t.startClock(stroke: 11) == t.duration)
    }

    @Test func emptyDrawing() {
        let t = InkTimeline([])
        #expect(t.duration == 0 && t.groupCount == 0 && t.size == .zero)
        #expect(t.frame(at: 1).finished == 0)
        #expect(t.groupsShown(progress: 0.5) == 0)
    }

    @Test func recolorBySlotInOrderOfFirstUse() {
        var t = Self.timeline([(Self.line(y: 0, duration: 1, color: Self.blue), 1),
                               (Self.line(y: 10, duration: 1, color: Self.black), 2.2),
                               (Self.line(y: 20, duration: 1, color: Self.blue), 3.4)])
        #expect(t.entries.map(\.colorSlot) == [0, 1, 0])
        #expect(t.colorCount == 2)
        let red = InkColor(r: 1, g: 0, b: 0), green = InkColor(r: 0, g: 1, b: 0)
        t.recolor([red, green])
        #expect(t.entries.map(\.stroke.color) == [red, green, red])
        t.recolor([green])
        #expect(t.entries.map(\.stroke.color) == [green, green, green])
    }

    // MARK: Onboarding drawings

    static var visualsDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "App/Onboarding/Visuals")
    }

    /// `NIB_WRITE_ONBOARDING_EDGE=<path>` writes a drawing for the simulator check of clipping: ink on the drawing's
    /// bounds on all sides. (The onboarding drawings themselves are written by a separate authoring tool.)
    @Test func writeEdgeDrawingWhenAsked() throws {
        guard let edge = ProcessInfo.processInfo.environment["NIB_WRITE_ONBOARDING_EDGE"] else { return }
        let blue = InkColor(r: 0x11 / 255, g: 0x7B / 255, b: 0xC5 / 255)
        let diagonal = EngineStroke(tool: .ballPen, color: blue, width: 8, points: (0...20).map { i in
            StrokePoint(x: 15 * Double(i), y: 10 * Double(i), t: Double(i) * 0.03, r: 4)
        })
        try NibInkFile.encode([NibInkFile.Stroke(stroke: Self.box(0, 0, 300, 200, r: 3), createdAt: Self.base.addingTimeInterval(0.6)),
                               NibInkFile.Stroke(stroke: diagonal, createdAt: Self.base.addingTimeInterval(1.5))])
            .write(to: URL(fileURLWithPath: edge))
    }

    /// Screen C's drawing plays in progress mode: a shelf, then ten books, one group each.
    @Test func arrivingDrawingHasAShelfAndTenBooks() throws {
        let t = try InkTimeline(nibInk: Data(contentsOf: Self.visualsDir.appending(path: "onboarding-arriving.nibink")))
        #expect(t.groupCount == 11)
        #expect(t.groupsShown(progress: 0) == 1 && t.groupsShown(progress: 0.1) == 2 && t.groupsShown(progress: 1) == 11)
    }
}
